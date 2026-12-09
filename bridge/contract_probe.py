#!/usr/bin/env python3
"""Bridge contract probe (S1-05a, extended S2-02 + Phase 2 writes).

Asserts the live Mission Control bridge contract against a running bridge:
  1. GET /api/health is public and returns 200 with ok=true + counts
  2. GET /api/board without a token returns 401
  3. GET /api/board with the X-Bridge-Token header returns 200 + tasks
  4. OPTIONS preflight returns 204 with the documented CORS headers
  5. POST /api/dispatch without a token returns 401 (never dispatches)
  6. An unknown path with a valid token returns 404
  7. S2-02 detail endpoints: /api/agents and /api/task/<id>[/runs|/events|/comments]
     are token-gated, return the documented shapes, and 404 on unknown task ids
  8. Phase 2 write endpoints (deliverable 15): POST /api/tasks and
     /api/tasks/:id/{comment,block,unblock,assign,archive} are token-gated,
     validate their bodies, move the task through the kanban CLI, and
     create is idempotent under a replayed idempotency_key. There is no
     /cancel endpoint.
  9. Composite Stop (deliverable 17): POST /api/tasks/:id/stop runs the
     reclaim -> block sequence in one request, ends with the task
     blocked and no new run, and survives a dispatcher tick that does
     respawn a merely-reclaimed control task.

The write probes MUTATE the board, so they only run when
BRIDGE_PROBE_WRITES=1 is set — use them against a fixture bridge (see
run_fixture_probe.py), never against production. Without the flag the
read-only groups still run and the write groups report SKIP.

Usage: BRIDGE_TOKEN=<token> python3 contract_probe.py [base_url]
Exits 0 when every assertion passes, 1 otherwise. Standard library only.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = (sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8791").rstrip("/")
TOKEN = os.environ.get("BRIDGE_TOKEN", "")

failures = []
total = 0


def check(name, cond, detail=""):
    global total
    total += 1
    print(f"{'PASS' if cond else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""))
    if not cond:
        failures.append(name)


def req(method, path, token=None, body=None):
    data = None
    r = urllib.request.Request(BASE + path, method=method)
    if body is not None:
        data = json.dumps(body).encode()
        r = urllib.request.Request(BASE + path, data=data, method=method)
        r.add_header("Content-Type", "application/json")
    if token:
        r.add_header("X-Bridge-Token", token)
    try:
        with urllib.request.urlopen(r, timeout=15) as resp:
            return resp.status, resp.headers, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode("utf-8", "replace")


def board_tasks(token):
    _, _, body = req("GET", "/api/board", token)
    return (json.loads(body) if body else {}).get("tasks") or []


def board_task(token, task_id):
    for t in board_tasks(token):
        if t.get("id") == task_id:
            return t
    return None


if not TOKEN:
    print("FAIL  BRIDGE_TOKEN env var is required")
    sys.exit(1)

status, headers, body = req("GET", "/api/health")
data = json.loads(body) if body else {}
check("health is public 200", status == 200, f"got {status}")
check("health body ok + counts", data.get("ok") is True and isinstance(data.get("counts"), dict))

status, _, _ = req("GET", "/api/board")
check("board anonymous is 401", status == 401, f"got {status}")

status, _, body = req("GET", "/api/board", TOKEN)
data = json.loads(body) if body else {}
check("board with token is 200", status == 200, f"got {status}")
check("board body has tasks + status_order",
      isinstance(data.get("tasks"), list) and isinstance(data.get("status_order"), list))

status, headers, _ = req("OPTIONS", "/api/board")
check("preflight is 204", status == 204, f"got {status}")
check("preflight CORS headers",
      headers.get("Access-Control-Allow-Origin") == "*"
      and "X-Bridge-Token" in (headers.get("Access-Control-Allow-Headers") or "")
      and "POST" in (headers.get("Access-Control-Allow-Methods") or ""))

status, _, _ = req("POST", "/api/dispatch")
check("dispatch anonymous is 401", status == 401, f"got {status}")

status, _, _ = req("GET", "/api/does-not-exist", TOKEN)
check("unknown path with token is 404", status == 404, f"got {status}")

# S2-02: Request Detail + Agents endpoints (read-only, token-gated)
status, _, _ = req("GET", "/api/agents")
check("agents anonymous is 401", status == 401, f"got {status}")

status, _, body = req("GET", "/api/agents", TOKEN)
data = json.loads(body) if body else {}
check("agents with token is 200 + list", status == 200 and isinstance(data.get("agents"), list),
      f"got {status}")

status, _, body = req("GET", "/api/board", TOKEN)
tasks = (json.loads(body) if body else {}).get("tasks") or []
if tasks:
    tid = tasks[0]["id"]
    status, _, body = req("GET", f"/api/task/{tid}", TOKEN)
    data = json.loads(body) if body else {}
    check("task detail is 200 + links", status == 200
          and isinstance(data.get("task"), dict)
          and isinstance(data.get("children"), list)
          and isinstance(data.get("parents"), list), f"got {status}")
    status, _, body = req("GET", f"/api/task/{tid}/runs", TOKEN)
    data = json.loads(body) if body else {}
    check("task runs is 200 + list", status == 200 and isinstance(data.get("runs"), list),
          f"got {status}")
    status, _, body = req("GET", f"/api/task/{tid}/events?limit=5", TOKEN)
    data = json.loads(body) if body else {}
    check("task events is 200 + paged list", status == 200
          and isinstance(data.get("events"), list) and len(data["events"]) <= 5,
          f"got {status}")
    status, _, body = req("GET", f"/api/task/{tid}/comments", TOKEN)
    data = json.loads(body) if body else {}
    check("task comments is 200 + list", status == 200 and isinstance(data.get("comments"), list),
          f"got {status}")
else:
    check("task detail endpoints (board empty, skipped)", False, "no tasks to probe")

status, _, _ = req("GET", "/api/task/no-such-task-id", TOKEN)
check("unknown task id is 404", status == 404, f"got {status}")

# Phase 2 write endpoints (deliverable 15) — mutating; fixture bridges only.
if os.environ.get("BRIDGE_PROBE_WRITES") == "1":
    key = f"probe-{int(time.time())}"
    create_body = {"title": "Probe task", "assignee": "default",
                   "tenant": "hcw", "idempotency_key": key}

    status, _, _ = req("POST", "/api/tasks", body=create_body)
    check("create anonymous is 401", status == 401, f"got {status}")

    status, _, _ = req("POST", "/api/tasks", TOKEN,
                       {"title": "Probe task", "assignee": "default"})
    check("create without idempotency_key is 400", status == 400, f"got {status}")

    status, _, body = req("POST", "/api/tasks", TOKEN, create_body)
    data = json.loads(body) if body else {}
    new_id = data.get("task_id")
    check("create with key is 201 + task id",
          status == 201 and data.get("ok") is True and bool(new_id), f"got {status}")

    status, _, body = req("POST", "/api/tasks", TOKEN, create_body)
    data = json.loads(body) if body else {}
    check("idempotent replay returns the same task id",
          data.get("ok") is True and data.get("task_id") == new_id
          and data.get("idempotent_replay") is True, f"got {status}")
    dupes = [t for t in board_tasks(TOKEN) if t.get("title") == "Probe task"]
    check("replay did not duplicate the task", len(dupes) == 1, f"found {len(dupes)}")

    if new_id:
        status, _, _ = req("POST", f"/api/tasks/{new_id}/comment", body={"text": "probe"})
        check("comment anonymous is 401", status == 401, f"got {status}")

        status, _, body = req("POST", f"/api/tasks/{new_id}/comment", TOKEN,
                              {"text": "probe comment", "author": "probe"})
        data = json.loads(body) if body else {}
        check("comment with token is ok", status == 200 and data.get("ok") is True,
              f"got {status}")
        _, _, body = req("GET", f"/api/task/{new_id}/comments", TOKEN)
        comments = (json.loads(body) if body else {}).get("comments") or []
        check("comment is visible on the task",
              any("probe comment" in str(v) for c in comments for v in c.values()))

        status, _, _ = req("POST", f"/api/tasks/{new_id}/block", body={"reason": "hold"})
        check("block anonymous is 401", status == 401, f"got {status}")

        status, _, body = req("POST", f"/api/tasks/{new_id}/block", TOKEN,
                              {"reason": "probe hold"})
        data = json.loads(body) if body else {}
        check("block with token is ok", status == 200 and data.get("ok") is True,
              f"got {status}")
        t = board_task(TOKEN, new_id)
        check("task shows blocked on the board", bool(t) and t.get("status") == "blocked",
              f"got {t.get('status') if t else 'missing'}")

        status, _, _ = req("POST", f"/api/tasks/{new_id}/unblock")
        check("unblock anonymous is 401", status == 401, f"got {status}")

        status, _, body = req("POST", f"/api/tasks/{new_id}/unblock", TOKEN, {})
        data = json.loads(body) if body else {}
        check("unblock with token is ok", status == 200 and data.get("ok") is True,
              f"got {status}")
        t = board_task(TOKEN, new_id)
        check("task is no longer blocked", bool(t) and t.get("status") != "blocked",
              f"got {t.get('status') if t else 'missing'}")

        status, _, _ = req("POST", f"/api/tasks/{new_id}/assign", body={"assignee": "editor"})
        check("assign anonymous is 401", status == 401, f"got {status}")

        status, _, body = req("POST", f"/api/tasks/{new_id}/assign", TOKEN,
                              {"assignee": "editor"})
        data = json.loads(body) if body else {}
        check("assign with token is ok", status == 200 and data.get("ok") is True,
              f"got {status}")
        t = board_task(TOKEN, new_id)
        check("board shows the new assignee", bool(t) and t.get("assignee") == "editor",
              f"got {t.get('assignee') if t else 'missing'}")

        status, _, _ = req("POST", f"/api/tasks/{new_id}/archive")
        check("archive anonymous is 401", status == 401, f"got {status}")

        status, _, body = req("POST", f"/api/tasks/{new_id}/archive", TOKEN, {})
        data = json.loads(body) if body else {}
        check("archive with token is ok", status == 200 and data.get("ok") is True,
              f"got {status}")
        t = board_task(TOKEN, new_id)
        check("task shows archived on the board", bool(t) and t.get("status") == "archived",
              f"got {t.get('status') if t else 'missing'}")

        status, _, _ = req("POST", "/api/tasks/no-such-task-id/comment", TOKEN,
                           {"text": "probe"})
        check("write to unknown task id is 404", status == 404, f"got {status}")

        status, _, _ = req("POST", f"/api/tasks/{new_id}/cancel", TOKEN, {})
        check("no /cancel endpoint exists (404)", status == 404, f"got {status}")
    else:
        check("write probes need a created task", False, "create returned no task id")

    # Composite Stop (deliverable 17) against the fixture's seeded
    # running task: one POST must reclaim + block and leave no new run.
    _, _, body = req("GET", "/api/task/t_running1/runs", TOKEN)
    runs_before = (json.loads(body) if body else {}).get("runs") or []
    run_ids_before = {r.get("id") for r in runs_before}

    status, _, _ = req("POST", "/api/tasks/t_running1/stop")
    check("stop anonymous is 401", status == 401, f"got {status}")

    status, _, _ = req("POST", "/api/tasks/no-such-task-id/stop", TOKEN, {})
    check("stop on unknown task id is 404", status == 404, f"got {status}")

    status, _, body = req("POST", "/api/tasks/t_running1/stop", TOKEN, {})
    data = json.loads(body) if body else {}
    stop_ev = data.get("stop") or {}
    check("stop on a running task is ok", status == 200 and data.get("ok") is True,
          f"got {status}")
    check("stop evidence reports the reclaim + block sequence",
          (stop_ev.get("reclaim") or {}).get("ok") is True
          and (stop_ev.get("block") or {}).get("ok") is True
          and bool(stop_ev.get("termination")))
    check("stop reports final status blocked",
          stop_ev.get("final_status") == "blocked",
          f"got {stop_ev.get('final_status')}")
    t = board_task(TOKEN, "t_running1")
    check("stopped task shows blocked on the board",
          bool(t) and t.get("status") == "blocked",
          f"got {t.get('status') if t else 'missing'}")

    _, _, body = req("GET", "/api/task/t_running1/runs", TOKEN)
    runs_after = (json.loads(body) if body else {}).get("runs") or []
    check("stop created no new run",
          {r.get("id") for r in runs_after} == run_ids_before,
          f"before {sorted(run_ids_before)} "
          f"after {sorted(r.get('id') for r in runs_after)}")
    latest = runs_after[0] if runs_after else {}
    check("the stopped run closed as reclaimed",
          latest.get("outcome") == "reclaimed", f"got {latest.get('outcome')}")

    # Respawn-risk control: a dispatcher tick respawns the control
    # task left merely reclaimed (ready) — proving the tick is real —
    # but must not touch the stopped task.
    status, _, _ = req("POST", "/api/dispatch", TOKEN)
    check("fixture dispatch pass runs", status == 200, f"got {status}")
    t = board_task(TOKEN, "t_ready1")
    check("dispatcher respawned the merely-reclaimed task",
          bool(t) and t.get("status") == "running",
          f"got {t.get('status') if t else 'missing'}")
    t = board_task(TOKEN, "t_running1")
    check("stopped task survives a dispatcher tick",
          bool(t) and t.get("status") == "blocked",
          f"got {t.get('status') if t else 'missing'}")
    _, _, body = req("GET", "/api/task/t_running1/runs", TOKEN)
    runs_final = (json.loads(body) if body else {}).get("runs") or []
    check("no respawn run after the tick",
          {r.get("id") for r in runs_final} == run_ids_before)
else:
    print("SKIP  write-endpoint probes (set BRIDGE_PROBE_WRITES=1 against a fixture bridge)")

print(f"\n{total - len(failures)}/{total} checks green" if not failures else f"\nFAILED: {failures}")
sys.exit(1 if failures else 0)
