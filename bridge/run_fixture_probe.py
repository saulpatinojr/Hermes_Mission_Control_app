#!/usr/bin/env python3
"""Fixture runner for the bridge contract probe (Phase 2 writes).

Builds the smallest honest fixture that exercises the bridge end to end:

  * a throwaway kanban.db with the tables/columns bridge.py reads
    (deliverable 11's store study), seeded with one task, run, comment
    and event so the read endpoints return real shapes;
  * a stub `hermes` executable on PATH implementing the kanban verbs
    the bridge shells out to (create / comment / block / unblock /
    assign / archive / reclaim / dispatch) against that same fixture
    DB, with the documented state semantics — create dedupes on
    --idempotency-key, block -> blocked, unblock -> ready,
    assign sets the assignee ('none' clears), archive -> archived,
    reclaim closes the running run (outcome 'reclaimed', terminated
    event) and requeues the task to ready, and a dispatch pass
    respawns every ready task — the respawn race the composite Stop
    (deliverable 17) is sequenced against;
  * the real bridge.py, spawned with BRIDGE_DB pointed at the fixture
    and BRIDGE_TOKEN set to a fixture-only token.

Then it runs contract_probe.py with BRIDGE_PROBE_WRITES=1 and exits
with the probe's exit code.

What this proves: the bridge's HTTP contract — auth, validation,
routing, CLI invocation, idempotency handling, and that CLI-driven
state changes are what the read endpoints then serve.

What it does NOT prove: that the installed Hermes build's real CLI
accepts exactly these flags or prints exactly this output, nor that
real dispatcher-tick timing matches the spike's ~30–60 s respawn
latencies — the fixture's tick is a single explicit dispatch call,
so it proves the stop's sequencing logic, not the live race margin.
The stub encodes the flag surface from the official kanban reference
as recorded in deliverable 15; verifying the bridge against the real
CLI and real tick timing on the Hermes host remains a deployment
step. The stub's reclaim always confirms termination, so the stop
endpoint's worker_bound-pid fallback leg is implemented but not
exercised here.

Usage: python3 run_fixture_probe.py   (standard library only)
"""
import os
import http.client
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.request
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN = "fixture+only/encoding?"
BASE = "http://127.0.0.1:8791"

SCHEMA = """
CREATE TABLE tasks (
    id TEXT PRIMARY KEY, title TEXT, body TEXT, assignee TEXT,
    status TEXT, tenant TEXT, created_at INTEGER, idempotency_key TEXT,
    workspace_path TEXT, result TEXT, completed_at INTEGER
);
CREATE TABLE task_links (parent_id TEXT, child_id TEXT);
CREATE TABLE task_comments (
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, author TEXT,
    body TEXT, created_at INTEGER
);
CREATE TABLE task_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, profile TEXT,
    outcome TEXT, status TEXT, started_at INTEGER, ended_at INTEGER,
    last_heartbeat_at INTEGER, summary TEXT, error TEXT, metadata TEXT
);
CREATE TABLE task_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, run_id INTEGER,
    kind TEXT, payload TEXT, created_at INTEGER
);
CREATE TABLE task_attachments (
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, filename TEXT,
    stored_path TEXT, content_type TEXT, size INTEGER, uploaded_by TEXT,
    created_at INTEGER
);
"""

STUB = '''#!/usr/bin/env python3
"""Stub `hermes` CLI for the bridge fixture: kanban verbs over BRIDGE_DB."""
import json, os, sqlite3, sys, time, uuid

def con():
    return sqlite3.connect(os.environ["BRIDGE_DB"])

def task_or_die(c, task_id):
    row = c.execute("SELECT id FROM tasks WHERE id = ?", (task_id,)).fetchone()
    if row is None:
        print(f"no such task: {task_id}", file=sys.stderr)
        sys.exit(1)

def main():
    args = sys.argv[1:]
    if len(args) < 2 or args[0] != "kanban":
        print("usage: hermes kanban <verb>", file=sys.stderr)
        return 1
    verb, rest = args[1], args[2:]
    c = con()
    if verb == "dispatch":
        with open(os.environ["FIXTURE_DISPATCH_LOG"], "a",
                  encoding="utf-8") as log:
            log.write("dispatch\\n")
        # A dispatcher tick respawns every requeued (ready) task — the
        # respawn risk reclaim leaves behind and block must beat.
        now = int(time.time())
        ready = [r[0] for r in c.execute(
            "SELECT id FROM tasks WHERE status = 'ready'").fetchall()]
        for tid in ready:
            c.execute(
                "INSERT INTO task_runs (task_id, profile, outcome, status,"
                " started_at) VALUES (?, 'default', NULL, 'running', ?)",
                (tid, now))
            c.execute("UPDATE tasks SET status = 'running' WHERE id = ?", (tid,))
        c.commit()
        print(f"dispatch pass complete (fixture): respawned {len(ready)}")
        return 0
    if verb == "create":
        title, assignee, tenant, key = None, None, None, None
        i = 0
        while i < len(rest):
            a = rest[i]
            if a == "--assignee":
                assignee = rest[i + 1]; i += 2
            elif a == "--tenant":
                tenant = rest[i + 1]; i += 2
            elif a == "--idempotency-key":
                key = rest[i + 1]; i += 2
            else:
                if title is None:
                    title = a
                i += 1
        if key:
            row = c.execute(
                "SELECT id FROM tasks WHERE idempotency_key = ?", (key,)).fetchone()
            if row:
                print(row[0])
                return 0
        task_id = "t_" + uuid.uuid4().hex[:8]
        c.execute(
            "INSERT INTO tasks (id, title, assignee, status, tenant, created_at,"
            " idempotency_key) VALUES (?, ?, ?, 'todo', ?, ?, ?)",
            (task_id, title, assignee, tenant, int(time.time()), key))
        c.commit()
        print(task_id)
        return 0
    if verb == "comment":
        author, pos = None, []
        i = 0
        while i < len(rest):
            if rest[i] == "--author":
                author = rest[i + 1]; i += 2
            else:
                pos.append(rest[i]); i += 1
        task_id, text = pos[0], " ".join(pos[1:])
        task_or_die(c, task_id)
        c.execute(
            "INSERT INTO task_comments (task_id, author, body, created_at)"
            " VALUES (?, ?, ?, ?)",
            (task_id, author or "unknown", text, int(time.time())))
        c.commit()
        print("comment added")
        return 0
    if verb == "block":
        task_or_die(c, rest[0])
        c.execute("UPDATE tasks SET status = 'blocked' WHERE id = ?", (rest[0],))
        c.commit()
        print("blocked")
        return 0
    if verb == "unblock":
        task_or_die(c, rest[0])
        c.execute("UPDATE tasks SET status = 'ready' WHERE id = ?", (rest[0],))
        c.commit()
        print("unblocked")
        return 0
    if verb in ("complete", "reopen-review"):
        task_or_die(c, rest[0])
        row = c.execute("SELECT status FROM tasks WHERE id = ?", (rest[0],)).fetchone()
        if row[0] != "review":
            print(f"cannot {verb} {rest[0]}: not in review", file=sys.stderr)
            return 1
        c.execute("UPDATE tasks SET status = ? WHERE id = ?",
                  ("done" if verb == "complete" else "ready", rest[0]))
        c.commit()
        print(verb)
        return 0
    if verb == "assign":
        task_or_die(c, rest[0])
        assignee = None if rest[1] == "none" else rest[1]
        c.execute("UPDATE tasks SET assignee = ? WHERE id = ?", (assignee, rest[0]))
        c.commit()
        print("assigned")
        return 0
    if verb == "archive":
        task_or_die(c, rest[0])
        c.execute("UPDATE tasks SET status = 'archived' WHERE id = ?", (rest[0],))
        c.commit()
        print("archived")
        return 0
    if verb == "reclaim":
        # Deliverable 17, variant A2: reclaim terminates the worker,
        # closes the run as 'reclaimed', records the termination in a
        # 'reclaimed' event — and requeues the task to ready, where a
        # dispatcher tick would respawn it if nothing blocks it first.
        task_or_die(c, rest[0])
        row = c.execute("SELECT status FROM tasks WHERE id = ?", (rest[0],)).fetchone()
        if row[0] != "running":
            print(f"cannot reclaim {rest[0]}: task is not running",
                  file=sys.stderr)
            return 1
        now = int(time.time())
        c.execute(
            "UPDATE task_runs SET outcome = 'reclaimed', status = 'reclaimed',"
            " ended_at = ? WHERE task_id = ? AND ended_at IS NULL",
            (now, rest[0]))
        c.execute("UPDATE tasks SET status = 'ready' WHERE id = ?", (rest[0],))
        c.execute(
            "INSERT INTO task_events (task_id, kind, payload, created_at)"
            " VALUES (?, 'reclaimed', ?, ?)",
            (rest[0], json.dumps({"termination_attempted": True,
                                  "terminated": True, "sigkill": False,
                                  "worker_bound": 424242}), now))
        c.commit()
        print(f"Reclaimed {rest[0]}")
        return 0
    print(f"unknown verb: {verb}", file=sys.stderr)
    return 1

if __name__ == "__main__":
    sys.exit(main())
'''


def _write(path, data):
    mode = "wb" if isinstance(data, bytes) else "w"
    with open(path, mode) as f:
        f.write(data)


def make_fixture(tmp):
    db = os.path.join(tmp, "kanban.db")
    # Phase 3 outputs fixture tree: a task workspace, a directory
    # outside every allowed root, an attachment store, a log root.
    # The Dec 9, 2026 widening adds a "team" tree (an agent work
    # area, allowed via BRIDGE_EXTRA_ROOTS) and a "profile" dir that
    # stands in for the profile root (deliberately never a root).
    ws = os.path.join(tmp, "ws")
    outside = os.path.join(tmp, "outside")
    attach = os.path.join(tmp, "attach")
    logs = os.path.join(tmp, "logs")
    workspaces = os.path.join(tmp, "workspaces")
    team = os.path.join(tmp, "team")
    evidence = os.path.join(team, "evidence")
    profile = os.path.join(tmp, "profile")
    for d in (ws, outside, attach, logs, workspaces, team, evidence,
              profile):
        os.mkdir(d)
    _write(os.path.join(ws, "report.txt"), "fixture report body\n")
    _write(os.path.join(ws, "page.html"), "<html><body>fixture page</body></html>\n")
    _write(os.path.join(ws, "blob.bin"), b"\x00\x01\x02binary\x00payload")
    _write(os.path.join(ws, ".env"), "FIXTURE_SECRET=not-a-real-secret\n")
    _write(os.path.join(ws, "config.yaml"), "fixture: agent-config\n")
    _write(os.path.join(ws, "big.txt"), "A" * (1024 * 1024 + 5000))
    _write(os.path.join(outside, "outside.txt"), "outside body\n")
    _write(os.path.join(attach, "att-file.txt"), "attachment body\n")
    _write(os.path.join(evidence, "evidence.txt"), "fixture evidence body\n")
    _write(os.path.join(team, "config.yaml"), "fixture: team agent-config\n")
    _write(os.path.join(profile, "loose.txt"), "profile root body\n")
    _write(os.path.join(logs, "t_seed0001.log"),
           "log line 1\nlog line 2\nlog line 3\n")
    symlink_ok = False
    try:
        os.symlink(os.path.join(outside, "outside.txt"),
                   os.path.join(ws, "link_out.txt"))
        os.symlink(os.path.join(outside, "outside.txt"),
                   os.path.join(evidence, "link_out2.txt"))
        symlink_ok = True
    except (OSError, NotImplementedError):
        pass
    import json as _json
    artifacts = [
        os.path.join(ws, "report.txt"),      # present, in-roots, text
        os.path.join(ws, "nope.txt"),        # recorded but missing -> 410
        os.path.join(outside, "outside.txt"),  # present, out-of-roots -> 403
        os.path.join(ws, ".env"),            # never-served name -> 403
        os.path.join(ws, "config.yaml"),     # agent config name -> 403
        os.path.join(ws, "page.html"),       # HTML served as text
        os.path.join(ws, "blob.bin"),        # binary -> metadata only
        os.path.join(ws, "big.txt"),         # > 1 MB text -> truncated
        os.path.join(evidence, "evidence.txt"),  # widened root -> served
        os.path.join(team, "config.yaml"),   # never-served, widened root -> 403
        os.path.join(profile, "loose.txt"),  # profile root, never a root -> 403
    ]
    if symlink_ok:
        artifacts.append(os.path.join(ws, "link_out.txt"))  # canonical escapes -> 403
        artifacts.append(os.path.join(evidence, "link_out2.txt"))  # escapes widened root -> 403
    meta1 = _json.dumps({"worker_output": "seed worker output",
                         "artifacts": artifacts})
    con = sqlite3.connect(db)
    con.executescript(SCHEMA)
    con.execute(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at,"
        " workspace_path) VALUES ('t_seed0001', 'Seed task', 'default', 'todo',"
        " 'hcw', 1, ?)", (ws,))
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at, summary, metadata)"
        " VALUES ('t_seed0001', 'default', 'done', 'done', 1, 2, 2,"
        " 'Seed run summary', ?)", (meta1,))
    # A summary-only run: text output, no artifacts (census case).
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at, summary, metadata)"
        " VALUES ('t_seed0001', 'default', 'done', 'done', 3, 4, 4,"
        " 'Second run summary only', '{}')")
    # An oversize summary: preview truncates at 64 KB, content does not.
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at, summary, metadata)"
        " VALUES ('t_seed0001', 'default', 'done', 'done', 5, 6, 6, ?, '{}')",
        ("S" * 70000,))
    # One attachment row for the seed task (the live store has none;
    # the honest-empty leg is probed on t_running1 instead).
    att_path = os.path.join(attach, "att-file.txt")
    con.execute(
        "INSERT INTO task_attachments (task_id, filename, stored_path,"
        " content_type, size, uploaded_by, created_at) VALUES"
        " ('t_seed0001', 'att-file.txt', ?, 'text/plain', 16, 'fixture', 5)",
        (att_path,))
    con.execute(
        "INSERT INTO task_comments (task_id, author, body, created_at)"
        " VALUES ('t_seed0001', 'fixture', 'seed comment', 1)")
    con.execute(
        "INSERT INTO task_events (task_id, kind, payload, created_at)"
        " VALUES ('t_seed0001', 'created', '{\"by\": \"fixture\"}', 1)")
    # A running task with an open run, for the composite-Stop probes:
    # its 'claimed' event carries the worker_bound pid (spike
    # attribution — the session's host process), never consulted by
    # the stub's reclaim, which always confirms termination.
    con.execute(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
        " VALUES ('t_running1', 'Running task', 'default', 'running', 'hcw', 2)")
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at) VALUES ('t_running1', 'default', NULL,"
        " 'running', 7, NULL, 7)")
    con.execute(
        "INSERT INTO task_events (task_id, kind, payload, created_at)"
        " VALUES ('t_running1', 'claimed', '{\"worker_bound\": 424242}', 7)")
    # Control for the respawn race: a task left merely reclaimed
    # (ready). A dispatcher tick must respawn this one — proving the
    # tick is real — while the stopped task above stays blocked.
    con.execute(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
        " VALUES ('t_ready1', 'Reclaimed task', 'default', 'ready', 'hcw', 3)")
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at) VALUES ('t_ready1', 'default',"
        " 'reclaimed', 'reclaimed', 2, 3, 3)")
    con.execute(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
        " VALUES ('t_blocked1', 'Blocked task', 'blocked-agent', 'blocked',"
        " 'hcw', 8)")
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at) VALUES ('t_blocked1', 'blocked-agent',"
        " 'done', 'done', 8, 9, 9)")
    con.execute(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
        " VALUES ('t_finished1', 'Finished task', 'finished-agent', 'done',"
        " 'hcw', 10)")
    con.execute(
        "INSERT INTO task_runs (task_id, profile, outcome, status, started_at,"
        " ended_at, last_heartbeat_at) VALUES ('t_finished1', 'finished-agent',"
        " 'done', 'done', 10, 11, 11)")
    # Two finished pieces of work that wait for a person's answer.
    con.executemany(
        "INSERT INTO tasks (id, title, assignee, status, tenant, created_at)"
        " VALUES (?, 'Task in review', 'review-agent', 'review', 'hcw', 12)",
        [("t_review1",), ("t_review2",)])
    con.commit()
    con.close()
    bin_dir = os.path.join(tmp, "bin")
    os.mkdir(bin_dir)
    stub = os.path.join(bin_dir, "hermes")
    with open(stub, "w") as f:
        f.write(STUB)
    os.chmod(stub, 0o755)
    roots = {"BRIDGE_LOG_ROOT": logs, "BRIDGE_WORKSPACES_ROOT": workspaces,
             "BRIDGE_ATTACH_ROOT": attach, "BRIDGE_EXTRA_ROOTS": team}
    return db, bin_dir, roots


def wait_for_health(proc, seconds=15):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if proc.poll() is not None:
            return False
        try:
            with urllib.request.urlopen(BASE + "/api/health", timeout=2) as r:
                if r.status == 200:
                    return True
        except Exception:
            time.sleep(0.25)
    return False


def fixture_request_status(method, path, header_value=None):
    target = urlsplit(BASE)
    connection = http.client.HTTPConnection(
        target.hostname, target.port, timeout=2)
    try:
        connection.putrequest(method, path)
        if header_value is not None:
            connection.putheader("X-Bridge-Token", header_value)
        connection.endheaders()
        response = connection.getresponse()
        response.read()
        return response.status
    except (OSError, TimeoutError):
        return None
    finally:
        connection.close()


def dispatch_count(path):
    try:
        with open(path, encoding="utf-8") as log:
            return sum(1 for line in log if line.strip() == "dispatch")
    except FileNotFoundError:
        return 0


def check_empty_token_auth():
    checks = []

    def check(label, condition, status=None):
        print(f"{'PASS' if condition else 'FAIL'}  {label}" +
              (f"  (got {status if status is not None else 'timeout'})"
               if status is not None or not condition else ""))
        checks.append(condition)

    health_status = fixture_request_status("GET", "/api/health")
    check("empty-token bridge keeps health public",
          health_status == 200, health_status)
    token_cases = (
        ("missing token", None),
        ("empty header token", ""),
        ("wrong header token", "wrong-fixture-token"),
        ("previous fixture token", TOKEN),
    )
    for route_name, method, path in (
        ("board", "GET", "/api/board"),
        ("write route", "POST", "/api/dispatch"),
    ):
        for label, presented in token_cases:
            status = fixture_request_status(method, path, presented)
            check(
                f"empty-token bridge rejects {label} on {route_name}",
                status == 401,
                status,
            )
    for route_name, method, path in (
        ("board", "GET", "/api/board?token="),
        ("write route", "POST", "/api/dispatch?token="),
    ):
        status = fixture_request_status(method, path)
        check(
            f"empty-token bridge rejects empty query token on {route_name}",
            status == 401,
            status,
        )
    return 0 if all(checks) else 1


def check_contract_probe_requires_base():
    env = dict(os.environ)
    env["BRIDGE_TOKEN"] = TOKEN
    env.pop("BRIDGE_PROBE_FIXTURE", None)
    result = subprocess.run(
        [sys.executable, os.path.join(HERE, "contract_probe.py")],
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
    )
    expected_message = (
        "FAIL  pass an explicit HTTPS base URL for a live probe; "
        "use run_fixture_probe.py for local checks"
    )
    passed = (
        result.returncode == 1
        and expected_message in result.stdout
        and "http://" not in result.stdout
        and TOKEN not in result.stdout
    )
    print(
        "{}  contract probe requires explicit live base and has no HTTP default".format(
            "PASS" if passed else "FAIL"
        )
    )
    return 0 if passed else 1


def check_contract_probe_rejects_malformed_base():
    env = dict(os.environ)
    env["BRIDGE_TOKEN"] = TOKEN
    env.pop("BRIDGE_PROBE_FIXTURE", None)
    result = subprocess.run(
        [
            sys.executable,
            os.path.join(HERE, "contract_probe.py"),
            "https://[::",
        ],
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
    )
    passed = (
        result.returncode == 1
        and "FAIL  the base URL is invalid; no token was sent" in result.stdout
        and "Traceback" not in result.stdout
        and "Traceback" not in result.stderr
        and TOKEN not in result.stdout
        and TOKEN not in result.stderr
    )
    print(
        "{}  malformed live base is refused without a traceback".format(
            "PASS" if passed else "FAIL"
        )
    )
    return 0 if passed else 1


def main():
    if check_contract_probe_requires_base() != 0:
        return 1
    if check_contract_probe_rejects_malformed_base() != 0:
        return 1

    tmp = tempfile.mkdtemp(prefix="bridge-fixture-")
    db, bin_dir, roots = make_fixture(tmp)
    env = dict(os.environ)
    env["HOME"] = tmp
    env["USERPROFILE"] = tmp
    env.pop("BRIDGE_CONFIG_FILE", None)
    env["BRIDGE_TOKEN"] = TOKEN
    env["BRIDGE_DB"] = db
    env["BRIDGE_PUSH_DB"] = os.path.join(tmp, "bridge-push.db")
    env["FIXTURE_DISPATCH_LOG"] = os.path.join(tmp, "dispatch-calls.log")
    env.update(roots)
    env["PATH"] = bin_dir + os.pathsep + env.get("PATH", "")
    env.pop("BRIDGE_TAILNET_IP", None)
    bridge = subprocess.Popen(
        [sys.executable, os.path.join(HERE, "bridge.py")],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        if not wait_for_health(bridge):
            print("FAIL  fixture bridge did not come up")
            return 1
        probe_env = dict(env)
        probe_env["BRIDGE_PROBE_WRITES"] = "1"
        probe_env["BRIDGE_PROBE_FIXTURE"] = "1"
        probe = subprocess.run(
            [sys.executable, os.path.join(HERE, "contract_probe.py"), BASE],
            env=probe_env)
        if probe.returncode != 0:
            return probe.returncode
    finally:
        bridge.terminate()
        try:
            bridge.wait(timeout=5)
        except subprocess.TimeoutExpired:
            bridge.kill()

    empty_env = dict(env)
    empty_env["BRIDGE_TOKEN"] = ""
    empty_bridge = subprocess.Popen(
        [sys.executable, os.path.join(HERE, "bridge.py")],
        env=empty_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True)
    try:
        if not wait_for_health(empty_bridge):
            print("FAIL  empty-token fixture bridge did not come up")
            return 1
        before = dispatch_count(env["FIXTURE_DISPATCH_LOG"])
        auth_status = check_empty_token_auth()
        after = dispatch_count(env["FIXTURE_DISPATCH_LOG"])
        no_dispatch = before == after
        print(
            f"{'PASS' if no_dispatch else 'FAIL'}  empty-token write attempts do not dispatch"
        )
        if auth_status != 0 or not no_dispatch:
            return 1
        doctor_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "doctor_probe.py")],
            timeout=120,
        )
        if doctor_probe.returncode != 0:
            return doctor_probe.returncode
        settings_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "settings_probe.py")],
            timeout=120,
        )
        if settings_probe.returncode != 0:
            return settings_probe.returncode
        # Pairing core and device-credential auth fixture tests.
        pairing_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "pairing_probe.py")],
            timeout=120,
        )
        if pairing_probe.returncode != 0:
            return pairing_probe.returncode
        device_auth_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "device_auth_probe.py")],
            timeout=120,
        )
        if device_auth_probe.returncode != 0:
            return device_auth_probe.returncode
        pairing_routes_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "pairing_routes_probe.py")],
            timeout=120,
        )
        if pairing_routes_probe.returncode != 0:
            return pairing_routes_probe.returncode
        pairing_cli_probe = subprocess.run(
            [sys.executable, "-B", os.path.join(HERE, "pairing_cli_probe.py")],
            timeout=120,
        )
        return pairing_cli_probe.returncode
    finally:
        empty_bridge.terminate()
        try:
            empty_bridge.wait(timeout=5)
        except subprocess.TimeoutExpired:
            empty_bridge.kill()


if __name__ == "__main__":
    sys.exit(main())
