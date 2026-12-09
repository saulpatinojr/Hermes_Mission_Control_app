import json, os, re, sqlite3, subprocess, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HOME = os.path.expandvars(r"%LOCALAPPDATA%\hermes")
DB = os.environ.get("BRIDGE_DB", "").strip() or os.path.join(HOME, "kanban.db")
TOKEN = os.environ.get("BRIDGE_TOKEN", "")
PORT = 8791
STATUS_ORDER = ["triage", "todo", "ready", "running", "blocked", "review", "done", "archived"]

def board():
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    con.row_factory = sqlite3.Row
    tasks = [dict(r) for r in con.execute(
        "SELECT id, title, status, assignee, tenant, created_at FROM tasks ORDER BY created_at")]
    counts = {}
    for t in tasks:
        counts[t["status"]] = counts.get(t["status"], 0) + 1
    con.close()
    return {"tasks": tasks, "counts": counts, "status_order": STATUS_ORDER}

def _con():
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    con.row_factory = sqlite3.Row
    return con

def task_detail(task_id):
    con = _con()
    row = con.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()
    if row is None:
        con.close()
        return None
    task = dict(row)
    parents = [r[0] for r in con.execute(
        "SELECT parent_id FROM task_links WHERE child_id = ?", (task_id,))]
    children = [r[0] for r in con.execute(
        "SELECT child_id FROM task_links WHERE parent_id = ?", (task_id,))]
    comments = con.execute(
        "SELECT COUNT(*) FROM task_comments WHERE task_id = ?", (task_id,)).fetchone()[0]
    runs = con.execute(
        "SELECT COUNT(*) FROM task_runs WHERE task_id = ?", (task_id,)).fetchone()[0]
    con.close()
    return {"task": task, "parents": parents, "children": children,
            "comment_count": comments, "run_count": runs}

def task_runs(task_id):
    con = _con()
    rows = [dict(r) for r in con.execute(
        "SELECT * FROM task_runs WHERE task_id = ? ORDER BY started_at DESC", (task_id,))]
    con.close()
    return rows

def task_events(task_id, limit, before):
    limit = max(1, min(limit, 500))
    con = _con()
    if before is not None:
        rows = [dict(r) for r in con.execute(
            "SELECT * FROM task_events WHERE task_id = ? AND id < ? ORDER BY id DESC LIMIT ?",
            (task_id, before, limit))]
    else:
        rows = [dict(r) for r in con.execute(
            "SELECT * FROM task_events WHERE task_id = ? ORDER BY id DESC LIMIT ?",
            (task_id, limit))]
    con.close()
    for r in rows:
        try:
            r["payload"] = json.loads(r["payload"]) if r.get("payload") else None
        except (ValueError, TypeError):
            pass
    next_before = rows[-1]["id"] if len(rows) == limit else None
    return {"events": rows, "next_before": next_before}

def task_comments(task_id):
    con = _con()
    rows = [dict(r) for r in con.execute(
        "SELECT * FROM task_comments WHERE task_id = ? ORDER BY created_at", (task_id,))]
    con.close()
    return rows

def run_kanban(args, timeout=90):
    """Run a supported `hermes kanban` CLI verb (argv form, never a shell
    string, so task titles and comment text cannot become shell syntax).
    Returns (ok, output tail) in the same shape as the dispatch route."""
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return r.returncode == 0, (r.stdout or r.stderr or "")[-400:]
    except Exception as e:
        return False, str(e)

def task_id_for_key(idem_key):
    """Id of the task already recorded under an idempotency key, or None.
    The store carries an idempotency_key column (deliverable 11) and
    create-with-key is the sanctioned dedup path (deliverable 15), so a
    replayed submission resolves to the original task instead of a copy."""
    try:
        con = _con()
        row = con.execute(
            "SELECT id FROM tasks WHERE idempotency_key = ?", (idem_key,)).fetchone()
        con.close()
        return row[0] if row else None
    except sqlite3.Error:
        return None

def _run_closed(run):
    if run is None:
        return False
    if run.get("ended_at") is not None:
        return True
    if run.get("outcome"):
        return True
    return (run.get("status") or "") not in ("", "running")

def reclaim_termination_evidence(task_id, pre_run, pre_event_max):
    """(terminated, how) for a reclaim: the pre-stop run is closed with
    outcome 'reclaimed', or a 'reclaimed' event recorded after the
    pre-stop snapshot reports terminated: true — the build's own
    termination report (deliverable 17, variant A2)."""
    if pre_run is not None:
        for r in task_runs(task_id):
            if r.get("id") == pre_run.get("id"):
                if (r.get("outcome") or "") == "reclaimed" and _run_closed(r):
                    return True, "reclaim closed the run (outcome: reclaimed)"
                break
    for e in task_events(task_id, 500, None)["events"]:
        if (e.get("id") or 0) <= pre_event_max:
            continue
        if e.get("kind") == "reclaimed":
            p = e.get("payload")
            if isinstance(p, dict) and p.get("terminated") is True:
                return True, "reclaimed event reports terminated: true"
    return False, ""

def _as_pid(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, int) and v > 0:
        return v
    if isinstance(v, dict):
        return _as_pid(v.get("pid"))
    if isinstance(v, str) and v.isdigit():
        return int(v)
    return None

def _worker_bound_pid(runs, events):
    """The session host pid, per the spike attribution (deliverables
    16/17): the worker_bound pid recorded in the task's run data or
    events — deliberately NOT runs.worker_pid, which named a different,
    short-lived process in both spikes while the worker_bound pid owned
    the session's model-server connection."""
    for run in runs:
        for key in ("worker_bound", "worker_bound_pid", "bound_pid"):
            pid = _as_pid(run.get(key))
            if pid:
                return pid
    for e in events:
        p = e.get("payload")
        if isinstance(p, dict):
            for key in ("worker_bound", "worker_bound_pid", "bound_pid"):
                pid = _as_pid(p.get(key))
                if pid:
                    return pid
    return None

def terminate_pid(pid):
    """Host-side helper for the composite stop's fallback leg: terminate
    one process by pid. Returns (ok, detail). taskkill on Windows (the
    Hermes host); SIGTERM with a SIGKILL escalation on POSIX."""
    if not isinstance(pid, int) or pid <= 0:
        return False, f"invalid pid: {pid!r}"
    if os.name == "nt":
        try:
            r = subprocess.run(["taskkill", "/PID", str(pid), "/F"],
                               capture_output=True, text=True, timeout=15)
            out = (r.stdout or r.stderr or "").strip()[-200:]
            return r.returncode == 0, out or f"taskkill rc={r.returncode}"
        except Exception as e:
            return False, str(e)
    import signal
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return True, f"pid {pid} already gone"
    except PermissionError as e:
        return False, f"no permission to terminate pid {pid}: {e}"
    except OSError as e:
        return False, str(e)
    time.sleep(0.3)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True, f"pid {pid} terminated by SIGTERM"
    except OSError:
        return True, f"SIGTERM delivered to pid {pid}"
    try:
        os.kill(pid, signal.SIGKILL)
        return True, f"pid {pid} required and received SIGKILL"
    except OSError as e:
        return False, str(e)

def agents():
    con = _con()
    rows = [dict(r) for r in con.execute(
        """SELECT profile,
                  COUNT(*) AS runs,
                  SUM(CASE WHEN outcome = 'done' OR status = 'done' THEN 1 ELSE 0 END) AS done,
                  SUM(CASE WHEN outcome = 'failed' OR status = 'failed' THEN 1 ELSE 0 END) AS failed,
                  MAX(COALESCE(ended_at, last_heartbeat_at, started_at)) AS last_active
           FROM task_runs GROUP BY profile ORDER BY profile""")]
    con.close()
    return rows

PAGE = """<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Hermes Mission Control</title>
<style>
body{background:#0b0e13;color:#e8ecf1;font-family:-apple-system,Segoe UI,Roboto,sans-serif;margin:0;padding:16px}
h1{font-size:19px;margin:0 0 2px} .sub{color:#8b94a3;font-size:12px;margin-bottom:14px}
.cols{display:flex;gap:10px;overflow-x:auto;padding-bottom:10px}
.col{min-width:210px;flex:1;background:#12161d;border:1px solid #232a35;border-radius:10px;padding:10px}
.col h2{font-size:12px;text-transform:uppercase;letter-spacing:.08em;color:#9fb0c3;margin:0 0 8px}
.card{background:#1a212c;border:1px solid #2a3442;border-radius:8px;padding:8px 10px;margin-bottom:8px;font-size:13px;line-height:1.35}
.who{display:inline-block;margin-top:6px;font-size:11px;color:#0b0e13;background:#7fd4a8;border-radius:20px;padding:1px 8px;font-weight:600}
.who.def{background:#5b8dd9;color:#fff}.who.ed{background:#e0a458}.who.st{background:#b48ce0}.who.so{background:#e07a9a}
button{background:#2f81f7;color:#fff;border:0;border-radius:8px;padding:9px 14px;font-size:14px;font-weight:600}
.dot{display:inline-block;width:9px;height:9px;border-radius:50%;background:#3fb950;margin-right:6px}
</style></head><body>
<h1><span class="dot"></span>Hermes Mission Control</h1>
<div class="sub">Phase 0 spike &middot; live from the Hermes host over Tailscale &middot; <span id="upd">loading</span></div>
<button id="nudge">Nudge dispatcher</button> <span id="msg" style="font-size:12px;color:#8b94a3"></span>
<div class="cols" id="cols" style="margin-top:14px"></div>
<script>
const tok = new URLSearchParams(location.search).get("token") || "";
const cls = a => a==="editor"?"ed":a==="strategist"?"st":a==="social"?"so":a==="default"?"def":"";
async function load(){
  const r = await fetch("/api/board?token="+tok); const d = await r.json();
  const cols = document.getElementById("cols"); cols.innerHTML = "";
  for(const s of d.status_order){
    const list = d.tasks.filter(t=>t.status===s); if(!list.length && (s==="archived"||s==="review")) continue;
    const c = document.createElement("div"); c.className="col";
    c.innerHTML = "<h2>"+s+" &middot; "+list.length+"</h2>";
    for(const t of list){
      const el = document.createElement("div"); el.className="card";
      el.textContent = t.title;
      if(t.assignee){ const w=document.createElement("span"); w.className="who "+cls(t.assignee); w.textContent=t.assignee; el.appendChild(document.createElement("br")); el.appendChild(w); }
      c.appendChild(el);
    }
    cols.appendChild(c);
  }
  document.getElementById("upd").textContent = "updated " + new Date().toLocaleTimeString();
}
document.getElementById("nudge").onclick = async () => {
  document.getElementById("msg").textContent = "nudging...";
  const r = await fetch("/api/dispatch?token="+tok, {method:"POST"});
  const d = await r.json();
  document.getElementById("msg").textContent = d.ok ? "dispatcher nudged" : ("error: " + (d.error||"unknown"));
  load();
};
load(); setInterval(load, 5000);
</script></body></html>"""

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "X-Bridge-Token, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Max-Age", "86400")
    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()
    def _auth(self, q):
        got = q.get("token", [""])[0] or self.headers.get("X-Bridge-Token") or ""
        ok = got == TOKEN
        if not ok:
            print(f"AUTH FAIL got_len={len(got)} want_len={len(TOKEN)}", flush=True)
        return ok
    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self._cors()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if u.path == "/api/health":
            b = board()
            return self._json({"ok": True, "service": "mission-control-bridge", "counts": b["counts"]})
        if not self._auth(q):
            return self._json({"ok": False, "error": "unauthorized"}, 401)
        if u.path == "/":
            body = PAGE.encode()
            self.send_response(200)
            self._cors()
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif u.path == "/api/board":
            self._json({"ok": True, **board()})
        elif u.path == "/api/agents":
            self._json({"ok": True, "agents": agents()})
        elif u.path.startswith("/api/task/"):
            parts = [p for p in u.path.split("/") if p]
            task_id = parts[2] if len(parts) >= 3 else ""
            sub = parts[3] if len(parts) >= 4 else ""
            if sub == "":
                d = task_detail(task_id)
                if d is None:
                    self._json({"ok": False, "error": "task not found"}, 404)
                else:
                    self._json({"ok": True, **d})
            elif sub == "runs":
                if task_detail(task_id) is None:
                    self._json({"ok": False, "error": "task not found"}, 404)
                else:
                    self._json({"ok": True, "runs": task_runs(task_id)})
            elif sub == "events":
                if task_detail(task_id) is None:
                    self._json({"ok": False, "error": "task not found"}, 404)
                else:
                    try:
                        limit = int(q.get("limit", ["100"])[0])
                    except ValueError:
                        limit = 100
                    try:
                        before = int(q.get("before", [""])[0]) if q.get("before", [""])[0] else None
                    except ValueError:
                        before = None
                    self._json({"ok": True, **task_events(task_id, limit, before)})
            elif sub == "comments":
                if task_detail(task_id) is None:
                    self._json({"ok": False, "error": "task not found"}, 404)
                else:
                    self._json({"ok": True, "comments": task_comments(task_id)})
            else:
                self._json({"ok": False, "error": "not found"}, 404)
        elif u.path == "/api/health":
            b = board()
            self._json({"ok": True, "service": "mission-control-bridge", "counts": b["counts"]})
        else:
            self._json({"ok": False, "error": "not found"}, 404)
    def _read_json(self):
        """Parsed JSON request body as a dict; {} for an empty body,
        None for a body that is present but not a JSON object."""
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = 0
        raw = self.rfile.read(n) if n > 0 else b""
        if not raw:
            return {}
        try:
            data = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None
        return data if isinstance(data, dict) else None
    def _create_task(self):
        body = self._read_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        title = (body.get("title") or "").strip()
        assignee = (body.get("assignee") or "").strip()
        tenant = (body.get("tenant") or "").strip() or None
        idem = (body.get("idempotency_key") or "").strip()
        if not title or not assignee:
            return self._json({"ok": False, "error": "title and assignee are required"}, 400)
        if not idem:
            return self._json({"ok": False, "error": "idempotency_key is required"}, 400)
        existing = task_id_for_key(idem)
        if existing:
            return self._json({"ok": True, "task_id": existing, "idempotent_replay": True})
        args = ["hermes", "kanban", "create", title,
                "--assignee", assignee, "--idempotency-key", idem]
        if tenant:
            args += ["--tenant", tenant]
        ok, out = run_kanban(args)
        if not ok:
            return self._json({"ok": False, "error": "kanban create failed", "output": out})
        task_id = task_id_for_key(idem)
        if not task_id:
            m = re.search(r"\bt_[0-9A-Za-z_-]+\b", out)
            task_id = m.group(0) if m else None
        return self._json({"ok": True, "task_id": task_id, "output": out}, 201)
    def _task_write(self, task_id, verb):
        if task_detail(task_id) is None:
            return self._json({"ok": False, "error": "task not found"}, 404)
        body = self._read_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        if verb == "comment":
            text = (body.get("text") or "").strip()
            if not text:
                return self._json({"ok": False, "error": "text is required"}, 400)
            args = ["hermes", "kanban", "comment"]
            author = (body.get("author") or "").strip()
            if author:
                args += ["--author", author]
            args += [task_id, text]
        elif verb == "block":
            reason = (body.get("reason") or "").strip()
            if not reason:
                return self._json({"ok": False, "error": "reason is required"}, 400)
            args = ["hermes", "kanban", "block", task_id, reason]
        elif verb == "unblock":
            args = ["hermes", "kanban", "unblock", task_id]
        elif verb == "assign":
            assignee = (body.get("assignee") or "").strip()
            if not assignee:
                return self._json({"ok": False, "error": "assignee is required"}, 400)
            args = ["hermes", "kanban", "assign", task_id, assignee]
        elif verb == "archive":
            args = ["hermes", "kanban", "archive", task_id]
        else:
            return self._json({"ok": False, "error": "not found"}, 404)
        ok, out = run_kanban(args)
        return self._json({"ok": ok, "task_id": task_id, "output": out})
    def _task_stop(self, task_id):
        """Composite Stop (deliverable 17): ONE server-side sequence —
        reclaim (fallback: terminate the worker_bound pid), then block
        back-to-back before the dispatcher's next tick can act on the
        requeued task, then confirm blocked + no respawn run before
        reporting success. Block alone is Hold and archive is Withdraw;
        this is the only route that claims to stop a running worker,
        so every failure path reports ok: false with its evidence."""
        detail = task_detail(task_id)
        if detail is None:
            return self._json({"ok": False, "error": "task not found"}, 404)
        pre_status = detail["task"].get("status")
        pre_runs = task_runs(task_id)
        pre_run_ids = {r.get("id") for r in pre_runs}
        pre_run = pre_runs[0] if pre_runs else None
        pre_events = task_events(task_id, 500, None)["events"]
        pre_event_max = max([e.get("id") or 0 for e in pre_events], default=0)
        ev = {"pre_status": pre_status,
              "pre_run_id": pre_run.get("id") if pre_run else None}
        if pre_status != "running":
            ev["reason"] = (f"task is not running (status: {pre_status}); Stop "
                            "applies to running tasks — Hold (block) or "
                            "Withdraw (archive) cover this state")
            return self._json({"ok": False, "task_id": task_id, "stop": ev})
        # 1. Reclaim-first: self-reports termination, auditable record.
        ok, out = run_kanban(["hermes", "kanban", "reclaim", task_id])
        ev["reclaim"] = {"ok": ok, "output": out}
        terminated, how = reclaim_termination_evidence(
            task_id, pre_run, pre_event_max)
        if not terminated:
            # Fallback: terminate the worker_bound pid (spike
            # attribution — never runs.worker_pid).
            pid = _worker_bound_pid(
                task_runs(task_id), task_events(task_id, 500, None)["events"])
            if pid is None:
                ev["reason"] = ("reclaim did not confirm termination and no "
                                "worker_bound pid is attributable from the "
                                "task's runs/events; refusing to guess")
                return self._json({"ok": False, "task_id": task_id, "stop": ev})
            kok, kdetail = terminate_pid(pid)
            ev["fallback_kill"] = {"pid": pid, "ok": kok, "detail": kdetail}
            if not kok:
                ev["reason"] = (f"fallback termination of worker_bound pid "
                                f"{pid} failed: {kdetail}")
                return self._json({"ok": False, "task_id": task_id, "stop": ev})
            how = f"worker_bound pid {pid} terminated via the host helper"
        ev["termination"] = how
        # 2. Block immediately, in the same request: reclaim requeues
        # the task and crash-retry respawns in ~30-60s, so the block
        # must land before the dispatcher's next tick (spike gaps:
        # ~12s and ~2s beat both latencies).
        bok, bout = run_kanban(["hermes", "kanban", "block", task_id,
                                "stopped from Mission Control"])
        ev["block"] = {"ok": bok, "output": bout}
        if not bok:
            ev["reason"] = ("worker terminated but the block failed; "
                            "the task may respawn")
            return self._json({"ok": False, "task_id": task_id, "stop": ev})
        # 3. Confirm before reporting success: status blocked, and no
        # new run beyond a 'blocked'-outcome absorption record (spike
        # 17, variant B: the block absorbing the requeue is recorded on
        # a run; a worker respawn is a new run of any other outcome).
        post = task_detail(task_id)
        final_status = post["task"].get("status") if post else None
        post_runs = task_runs(task_id)
        new_runs = [r for r in post_runs if r.get("id") not in pre_run_ids]
        respawn = [r for r in new_runs if (r.get("outcome") or "") != "blocked"]
        latest = post_runs[0] if post_runs else None
        ev["final_status"] = final_status
        ev["latest_run"] = ({"id": latest.get("id"),
                             "outcome": latest.get("outcome"),
                             "status": latest.get("status")} if latest else None)
        ev["new_runs"] = [r.get("id") for r in new_runs]
        if final_status != "blocked":
            ev["reason"] = f"final status is {final_status}, not blocked"
            return self._json({"ok": False, "task_id": task_id, "stop": ev})
        if respawn:
            ev["reason"] = ("task respawned after the stop sequence (new "
                            f"run(s): {[r.get('id') for r in respawn]}); "
                            "the stop did not hold")
            return self._json({"ok": False, "task_id": task_id, "stop": ev})
        return self._json({"ok": True, "task_id": task_id, "stop": ev})
    def do_POST(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if not self._auth(q):
            return self._json({"ok": False, "error": "unauthorized"}, 401)
        if u.path == "/api/dispatch":
            try:
                r = subprocess.run("hermes kanban dispatch", shell=True, capture_output=True, text=True, timeout=90)
                self._json({"ok": r.returncode == 0, "output": (r.stdout or r.stderr or "")[-400:]})
            except Exception as e:
                self._json({"ok": False, "error": str(e)}, 500)
        elif u.path == "/api/tasks":
            self._create_task()
        else:
            m = re.fullmatch(r"/api/tasks/([^/]+)/(comment|block|unblock|assign|archive|stop)", u.path)
            if m and m.group(2) == "stop":
                self._task_stop(m.group(1))
            elif m:
                self._task_write(m.group(1), m.group(2))
            else:
                self._json({"ok": False, "error": "not found"}, 404)

if __name__ == "__main__":
    servers = []
    hosts = ["127.0.0.1"]
    tailnet_ip = os.environ.get("BRIDGE_TAILNET_IP", "").strip()
    if tailnet_ip:
        hosts.append(tailnet_ip)
    for host in hosts:
        srv = ThreadingHTTPServer((host, PORT), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        servers.append(srv)
        print(f"bridge listening on {host}:{PORT} token_len={len(TOKEN)}", flush=True)
    threading.Event().wait()
