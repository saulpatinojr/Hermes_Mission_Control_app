import json, os, re, sqlite3, subprocess, threading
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
