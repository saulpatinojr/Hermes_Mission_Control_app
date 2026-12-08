#!/usr/bin/env python3
"""Bridge contract probe (S1-05a).

Asserts the live Mission Control bridge contract against a running bridge:
  1. GET /api/health is public and returns 200 with ok=true + counts
  2. GET /api/board without a token returns 401
  3. GET /api/board with the X-Bridge-Token header returns 200 + tasks
  4. OPTIONS preflight returns 204 with the documented CORS headers
  5. POST /api/dispatch without a token returns 401 (never dispatches)
  6. An unknown path with a valid token returns 404
  7. S2-02 detail endpoints: /api/agents and /api/task/<id>[/runs|/events|/comments]
     are token-gated, return the documented shapes, and 404 on unknown task ids

Usage: BRIDGE_TOKEN=<token> python3 contract_probe.py [base_url]
Exits 0 when every assertion passes, 1 otherwise. Standard library only.
"""
import json
import os
import sys
import urllib.error
import urllib.request

BASE = (sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8791").rstrip("/")
TOKEN = os.environ.get("BRIDGE_TOKEN", "")

failures = []


def check(name, cond, detail=""):
    print(f"{'PASS' if cond else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""))
    if not cond:
        failures.append(name)


def req(method, path, token=None):
    r = urllib.request.Request(BASE + path, method=method)
    if token:
        r.add_header("X-Bridge-Token", token)
    try:
        with urllib.request.urlopen(r, timeout=15) as resp:
            return resp.status, resp.headers, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode("utf-8", "replace")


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

print(f"\n{12 - len(failures)}/12 groups green" if not failures else f"\nFAILED: {failures}")
sys.exit(1 if failures else 0)
