#!/usr/bin/env python3
"""Acceptance probe for Argon Phase 1/2 bridge data (pressure counters,
output provenance, official add-on manifest). Fixture store only; proves
header-only auth, honest unknown intervals, no score/telemetry invention,
record-level provenance confidence, and that unofficial or missing plugins
are never listed. Usage: python3 argon12_probe.py"""
import hashlib, json, os, sqlite3, subprocess, sys, tempfile, time
import urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN, PORT = "argon12-fixture-token", 8794
BASE = f"http://127.0.0.1:{PORT}"
passed = failed = 0

def check(name, cond, detail=""):
    global passed, failed
    passed, failed = passed + bool(cond), failed + (not cond)
    print(f"  {'ok  ' if cond else 'FAIL'} {name} {'' if cond else detail}")

def fetch(path, token=TOKEN):
    req = urllib.request.Request(BASE + path)
    if token:
        req.add_header("X-Bridge-Token", token)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())

def main():
    tmp = tempfile.mkdtemp(prefix="argon12-")
    work, plugins = os.path.join(tmp, "work"), os.path.join(tmp, "plugins")
    os.makedirs(work); os.makedirs(plugins)
    shared = os.path.join(work, "doc.md")
    open(shared, "wb").write(b"hello provenance\n")
    outside = os.path.join(tmp, "outside.md"); open(outside, "w").write("x")
    db = os.path.join(tmp, "kanban.db"); c = sqlite3.connect(db)
    c.executescript("""
CREATE TABLE tasks (id TEXT PRIMARY KEY,title TEXT,body TEXT,assignee TEXT,
 status TEXT,tenant TEXT,created_at INTEGER,idempotency_key TEXT,
 workspace_path TEXT,result TEXT,completed_at INTEGER,
 consecutive_failures INTEGER,block_recurrences INTEGER,last_heartbeat_at INTEGER);
CREATE TABLE task_links (parent_id TEXT,child_id TEXT);
CREATE TABLE task_comments (id INTEGER PRIMARY KEY AUTOINCREMENT,task_id TEXT,author TEXT,body TEXT,created_at INTEGER);
CREATE TABLE task_runs (id INTEGER PRIMARY KEY AUTOINCREMENT,task_id TEXT,profile TEXT,outcome TEXT,status TEXT,started_at INTEGER,ended_at INTEGER,last_heartbeat_at INTEGER,summary TEXT,error TEXT,metadata TEXT);
CREATE TABLE task_events (id INTEGER PRIMARY KEY AUTOINCREMENT,task_id TEXT NOT NULL,run_id INTEGER,kind TEXT NOT NULL,payload TEXT,created_at INTEGER NOT NULL);
CREATE TABLE task_attachments (id INTEGER PRIMARY KEY AUTOINCREMENT,task_id TEXT,filename TEXT,stored_path TEXT,content_type TEXT,size INTEGER,uploaded_by TEXT,created_at INTEGER);
""")
    c.execute("INSERT INTO tasks VALUES ('t_a','A',NULL,'forge','done','arch',1000,NULL,NULL,NULL,1600,0,0,1500)")
    c.execute("INSERT INTO tasks VALUES ('t_b','B',NULL,'sage','blocked','arch',1000,NULL,NULL,NULL,NULL,2,1,NULL)")
    ev = [("t_a",None,"created",{"by":"x"},1000),("t_a",None,"promoted",None,1100),
          ("t_a",1,"claimed",{},1200),("t_a",1,"crashed",{"retry_status":"ready"},1300),
          ("t_a",2,"claimed",{},1400),("t_a",2,"heartbeat",None,1500),
          ("t_a",2,"completed",{},1600),
          ("t_b",None,"created",{"status":"ready"},1000),("t_b",3,"claimed",{},1100),
          ("t_b",3,"crashed",{"retry_status":"ready"},1200),
          ("t_b",3,"gave_up",{"retry_status":"ready"},1200)]
    c.executemany("INSERT INTO task_events(task_id,run_id,kind,payload,created_at) VALUES (?,?,?,?,?)",
                  [(a,b,k,json.dumps(p) if p is not None else None,t) for a,b,k,p,t in ev])
    runs = [(1,"t_a","forge","crashed","crashed",1200,1300,None,None,"boom",{}),
            (2,"t_a","forge","completed","done",1400,1600,1500,"done text",None,{"artifacts":[shared,outside]}),
            (3,"t_b","sage","crashed","crashed",1100,1200,None,None,"x",{"artifacts":[shared]})]
    c.executemany("INSERT INTO task_runs VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                  [r[:-1]+(json.dumps(r[-1]),) for r in runs])
    c.commit(); c.close()
    for name, ver in (("official-one","1.2.3"),("local-thing","0.1")):
        os.makedirs(os.path.join(plugins,name))
        open(os.path.join(plugins,name,"plugin.yaml"),"w").write(
            f'name: {name}\nkind: platform\nversion: "{ver}"\nauthor: NousResearch\n'
            "description: >\n  folded, skipped\nrequires_env:\n  - SECRET_NAME\n")
    json.dump({"official-one":{"catalog":{"tier":"official","repo":"https://example.invalid/official","sha":"abc"},"pinned":True},
               "local-thing":{"catalog":{"tier":"community"}},
               "gone":{"catalog":{"tier":"official"}}},
              open(os.path.join(plugins,".install-metadata.json"),"w"))
    env = {**os.environ,"BRIDGE_DB":db,"BRIDGE_TOKEN":TOKEN,"BRIDGE_PORT":str(PORT),
           "BRIDGE_EXTRA_ROOTS":work,"BRIDGE_PLUGINS_ROOT":plugins,
           "BRIDGE_LOG_ROOT":os.path.join(tmp,"logs"),
           "BRIDGE_WORKSPACES_ROOT":os.path.join(tmp,"ws"),
           "BRIDGE_ATTACH_ROOT":os.path.join(tmp,"att")}
    env.pop("BRIDGE_TAILNET_IP",None)
    proc = subprocess.Popen([sys.executable,os.path.join(HERE,"bridge.py")],
                            env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    try:
        for _ in range(50):
            try:
                if fetch("/api/health",token=None)[0]==200: break
            except Exception: time.sleep(.1)
        check("anon pressure 401", fetch("/api/pressure",token=None)[0]==401)
        check("token in URL 400", fetch(f"/api/pressure?token={TOKEN}")[0]==400)
        code,p = fetch("/api/pressure"); check("pressure 200 derived",code==200 and p["derived"] and p["basis"]["score"] is None)
        a = next(t for t in p["tasks"] if t["task_id"]=="t_a")
        check("unknown interval kept", a["time_in_state_seconds"].get("unknown")==100,a)
        check("ready/running intervals", a["time_in_state_seconds"].get("ready")==200 and a["time_in_state_seconds"].get("running")==300,a)
        check("counters+respawn", a["event_counts"]["crashed"]==1 and a["respawns"]==1 and a["runs"]==2)
        b = next(t for t in p["tasks"] if t["task_id"]=="t_b")
        check("gave_up is blocked, recon matches", b["reconstructed_status"]=="blocked" and b["reconstruction_matches"] and b["consecutive_failures"]==2)
        check("no invented telemetry", "tool_errors" in p["basis"]["absent"] and all("tool_errors" not in t for t in p["tasks"]))
        check("agent counters", any(x["profile"]=="forge" and x["runs"]==2 for x in p["agents"]))
        code,v = fetch("/api/task/t_a/outputs/art:2:0/provenance")
        check("artifact partial+hash", code==200 and v["confidence"]=="partial" and v["sha256"]==hashlib.sha256(b"hello provenance\n").hexdigest(),v)
        check("cross-task refs/origin/last", len(v["references"])==2 and v["origin"]["profile"]=="sage" and v["last_recorded_by"]["profile"]=="forge" and v["contributors"]==["forge","sage"])
        check("no path or span fake", shared not in json.dumps(v) and v["span_provenance"] is None)
        code,v = fetch("/api/task/t_a/outputs/art:2:1/provenance")
        check("outside is external, unread", v["confidence"]=="external" and v["sha256"] is None)
        code,v = fetch("/api/task/t_a/outputs/sum:2/provenance")
        check("store text verified", v["confidence"]=="verified" and v["sha256"]==hashlib.sha256(b"done text").hexdigest())
        check("wrong task output 404", fetch("/api/task/t_b/outputs/art:2:0/provenance")[0]==404)
        check("existing board still works", fetch("/api/board")[0]==200)
        check("existing outputs still works", fetch("/api/task/t_a/outputs")[0]==200)
        code,v = fetch("/api/addons")
        check("official present only", code==200 and [x["id"] for x in v["addons"]]==["official-one"] and v["unverified_present_count"]==1,v)
        check("manifest fields, enabled null", v["addons"][0]["version"]=="1.2.3" and v["addons"][0]["enabled"] is None and v["addons"][0]["description"] is None)
        check("no env names leaked", "SECRET_NAME" not in json.dumps(v))
        check("addons anon 401", fetch("/api/addons",token=None)[0]==401)
    finally:
        proc.terminate()
    print(f"\n{passed} passed, {failed} failed")
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
