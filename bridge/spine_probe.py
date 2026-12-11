#!/usr/bin/env python3
"""Acceptance probe for the Argon Phase 0 event spine (bridge.py).

Spawns the real bridge over a throwaway store whose task_events table
matches the live schema (INTEGER PRIMARY KEY AUTOINCREMENT) and proves,
with fixture mutations only:

  * header-only auth (anonymous 401; a token in the URL is refused);
  * a transactional snapshot whose seq names the board it returns;
  * SSE delivery in seq order, heartbeats, and the concurrent-stream cap;
  * disconnect/reconnect resume via Last-Event-ID with no lost and no
    duplicated events;
  * a bridge restart mid-stream: same stream_id, resume from the store,
    events written while the bridge was down are delivered;
  * reconstruction: snapshot + applied events == GET /api/board truth,
    including a created, a moved, and a removed task, and replaying an
    already-applied event changes nothing;
  * explicit snapshot_required (409) for a cursor older than the bounded
    ring, a cursor ahead of the log, and a mismatched stream_id.

What it does NOT prove: that the installed Hermes build records an event
for every mutation a client cares about (it does not -- see the bridge
README's spine scope), or live delivery latency under real load.

Usage: python3 spine_probe.py   (standard library only)
"""
import http.client
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN = "fixture-spine-token"
PORT = 8793
BASE = f"http://127.0.0.1:{PORT}"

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
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL,
    run_id INTEGER, kind TEXT NOT NULL, payload TEXT,
    created_at INTEGER NOT NULL
);
CREATE TABLE task_attachments (
    id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, filename TEXT,
    stored_path TEXT, content_type TEXT, size INTEGER, uploaded_by TEXT,
    created_at INTEGER
);
"""

passed = failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print(f"  ok   {name}")
    else:
        failed += 1
        print(f"  FAIL {name}  {detail}")


def fetch(path, token=TOKEN, headers=None):
    req = urllib.request.Request(BASE + path)
    if token:
        req.add_header("X-Bridge-Token", token)
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode())


class Stream:
    """One SSE connection, parsed into (event, id, data) plus comments."""

    def __init__(self, after=None, path="/api/spine/stream"):
        self.con = http.client.HTTPConnection("127.0.0.1", PORT, timeout=10)
        headers = {"X-Bridge-Token": TOKEN}
        if after is not None:
            headers["Last-Event-ID"] = str(after)
        self.con.request("GET", path, headers=headers)
        self.resp = self.con.getresponse()
        self.comments = []

    def read_events(self, want, kinds=("kanban",), seconds=10):
        out, name, seq, data = [], None, None, None
        deadline = time.time() + seconds
        while len(out) < want and time.time() < deadline:
            line = self.resp.readline().decode().rstrip("\n")
            if not line:
                if name is not None:
                    if name in kinds:
                        out.append((name, seq, json.loads(data) if data else None))
                    name, seq, data = None, None, None
                continue
            if line.startswith(":"):
                self.comments.append(line)
            elif line.startswith("id: "):
                seq = int(line[4:])
            elif line.startswith("event: "):
                name = line[7:]
            elif line.startswith("data: "):
                data = line[6:]
        return out

    def close(self):
        self.resp.close()
        self.con.close()


def main():
    tmp = tempfile.mkdtemp(prefix="spine-fixture-")
    db = os.path.join(tmp, "kanban.db")
    c = sqlite3.connect(db)
    c.executescript(SCHEMA)
    c.execute("INSERT INTO tasks (id,title,assignee,status,tenant,created_at)"
              " VALUES ('t_a','Alpha','storm','todo','arch',100)")
    c.execute("INSERT INTO tasks (id,title,assignee,status,tenant,created_at)"
              " VALUES ('t_b','Beta','forge','running','arch',101)")
    c.execute("INSERT INTO task_events (task_id,kind,created_at)"
              " VALUES ('t_a','created',100),('t_b','created',101)")
    c.commit()
    c.close()

    def mutate(fn):
        con = sqlite3.connect(db)
        fn(con)
        con.commit()
        con.close()

    def event(con, task_id, kind, payload=None):
        con.execute(
            "INSERT INTO task_events (task_id,kind,payload,created_at)"
            " VALUES (?,?,?,?)",
            (task_id, kind, json.dumps(payload) if payload else None,
             int(time.time())))

    env = dict(os.environ)
    env.update({"BRIDGE_DB": db, "BRIDGE_TOKEN": TOKEN,
                "BRIDGE_PORT": str(PORT), "BRIDGE_SPINE_BUFFER": "10",
                "BRIDGE_SPINE_POLL_SECONDS": "0.05",
                "BRIDGE_SPINE_HEARTBEAT_SECONDS": "0.2",
                "BRIDGE_SPINE_MAX_STREAMS": "2",
                "BRIDGE_PUSH_DB": os.path.join(tmp, "push.db")})
    for v in ("BRIDGE_TAILNET_IP", "BRIDGE_ENV_ID", "BRIDGE_ENV_NAME",
              "BRIDGE_ENV_ROLE", "BRIDGE_VAPID_PUBLIC_KEY"):
        env.pop(v, None)

    def start():
        proc = subprocess.Popen(
            [sys.executable, os.path.join(HERE, "bridge.py")], env=env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for _ in range(100):
            try:
                code, _ = fetch("/api/health", token=None)
                if code == 200:
                    return proc
            except Exception:
                pass
            time.sleep(0.1)
        raise RuntimeError("bridge did not come up")

    bridge = start()
    applied = []
    try:
        print("auth + snapshot")
        check("anonymous snapshot is 401",
              fetch("/api/spine/snapshot", token=None)[0] == 401)
        check("token in the URL is refused (400)",
              fetch(f"/api/spine/stream?token={TOKEN}")[0] == 400)
        check("wrong header token is 401",
              fetch("/api/spine/snapshot", token="nope")[0] == 401)
        code, snap = fetch("/api/spine/snapshot")
        check("snapshot 200 with seq/stream/board/agents",
              code == 200 and snap["seq"] == 2 and snap["stream_id"]
              and len(snap["board"]["tasks"]) == 2
              and snap["agents"] == [], str(snap)[:300])
        state = {t["id"]: t for t in snap["board"]["tasks"]}

        print("live stream, heartbeat, stream cap")
        s1 = Stream(after=snap["seq"])
        hello = s1.read_events(1, kinds=("hello",))
        check("stream hello carries bounds",
              bool(hello) and hello[0][2]["head_seq"] == 2
              and hello[0][2]["stream_id"] == snap["stream_id"])
        s2 = Stream(after=snap["seq"])
        s2.read_events(1, kinds=("hello",))
        code, _ = fetch("/api/spine/stream?after=2")
        check("third concurrent stream is 503 (cap 2)", code == 503)
        s2.close()
        time.sleep(0.5)  # idle: heartbeats at 0.2s
        mutate(lambda con: (
            con.execute("INSERT INTO tasks (id,title,assignee,status,"
                        "tenant,created_at) VALUES ('t_c','Gamma','sage',"
                        "'ready','arch',102)"),
            event(con, "t_c", "created"),
            con.execute("UPDATE tasks SET status='blocked' WHERE id='t_b'"),
            event(con, "t_b", "blocked", {"reason": "fixture"})))
        got = s1.read_events(2)
        check("heartbeat comments arrived while idle",
              any("heartbeat" in x for x in s1.comments), str(s1.comments))
        check("live events in seq order with SSE ids",
              [g[1] for g in got] == [3, 4]
              and [g[2]["seq"] for g in got] == [3, 4]
              and got[1][2]["payload"] == {"reason": "fixture"}
              and got[1][2]["task"]["status"] == "blocked", str(got)[:300])
        applied += [g[2] for g in got]
        s1.close()

        print("disconnect / reconnect resume")
        mutate(lambda con: (
            con.execute("UPDATE tasks SET status='running' WHERE id='t_c'"),
            event(con, "t_c", "claimed")))
        time.sleep(0.6)  # a heartbeat notices the closed streams
        s3 = Stream(after=4)
        got = s3.read_events(1)
        check("resume delivers exactly the missed event",
              [g[1] for g in got] == [5], f"status={s3.resp.status} {got}"[:200])
        applied += [g[2] for g in got]

        print("bridge restart mid-stream")
        bridge.terminate()
        bridge.wait(timeout=10)
        s3.close()
        mutate(lambda con: (
            con.execute("UPDATE tasks SET status='done' WHERE id='t_c'"),
            event(con, "t_c", "completed"),
            con.execute("DELETE FROM tasks WHERE id='t_a'"),
            event(con, "t_a", "archived")))
        bridge = start()
        code, catch = fetch(f"/api/spine/events?after=5"
                            f"&stream_id={snap['stream_id']}")
        check("after restart: same stream_id, downtime events kept",
              code == 200 and catch["stream_id"] == snap["stream_id"]
              and [e["seq"] for e in catch["events"]] == [6, 7]
              and catch["events"][1]["task"] is None, str(catch)[:300])
        applied += catch["events"]

        print("reconstruction vs /api/board")
        check("applied seqs: no loss, no duplicates",
              [e["seq"] for e in applied] == [3, 4, 5, 6, 7])
        for e in applied + applied[-1:]:  # replay last: must be a no-op
            if e["task"] is None:
                state.pop(e["task_id"], None)
            else:
                state[e["task"]["id"]] = e["task"]
        code, board = fetch("/api/board")
        truth = {t["id"]: t for t in board["tasks"]}
        check("snapshot + events == board truth", state == truth,
              f"{state} != {truth}")
        check("existing board/events routes still answer",
              code == 200 and fetch("/api/events?limit=3")[0] == 200
              and fetch("/api/agents")[0] == 200)

        print("bounded ring / cursor honesty")
        def flood(con):
            for _ in range(15):
                event(con, "t_b", "heartbeat")
        mutate(flood)
        time.sleep(0.3)
        code, old = fetch("/api/spine/events?after=2")
        check("cursor older than ring -> 409 snapshot_required",
              code == 409 and old["error"] == "snapshot_required"
              and old["oldest_seq"] > 3, str(old))
        code, _ = fetch("/api/spine/stream?after=2")
        check("stream with old cursor -> 409, not a silent gap", code == 409)
        code, fut = fetch("/api/spine/events?after=9999")
        check("cursor ahead of log -> 409",
              code == 409 and fut["error"] == "snapshot_required")
        code, mis = fetch("/api/spine/events?after=22&stream_id=deadbeef")
        check("mismatched stream_id -> 409",
              code == 409 and mis["error"] == "snapshot_required")
        code, bad = fetch("/api/spine/events?after=banana")
        check("non-integer cursor -> 400", code == 400)
        code, snap2 = fetch("/api/spine/snapshot")
        check("fresh snapshot recovers at head",
              code == 200 and snap2["seq"] == 22
              and snap2["head_seq"] == 22, str(snap2)[:200])
        code, page = fetch(f"/api/spine/events?after={snap2['oldest_seq']-1}"
                           "&limit=4")
        check("catch-up paging: limit, next_after, has_more",
              code == 200 and len(page["events"]) == 4
              and page["has_more"] is True
              and page["next_after"] == page["events"][-1]["seq"])
    finally:
        bridge.terminate()
        try:
            bridge.wait(timeout=10)
        except subprocess.TimeoutExpired:
            bridge.kill()
    print(f"\nspine probe: {passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
