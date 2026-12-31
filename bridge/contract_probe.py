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
 10. Phase 3 (deliverable 18): GET /api/events (board-level feed) and
     the outputs routes (/api/outputs, /api/task/<id>/outputs[/<id>])
     are token-gated and return the documented shapes; the fixture
     group asserts every SS2 safety case — missing file 410,
     out-of-roots 403, never-served 403, symlink escape 403, HTML as
     text, binary metadata-only, 64 KB preview / 1 MB content caps,
     honest empty attachments.
  11. Native push registration: header-only authorization, strict body
      validation, idempotent preference updates/removal, and persistence
      in the bridge-owned push store separate from the kanban database.

The write probes MUTATE the board, so they only run when
BRIDGE_PROBE_WRITES=1 is set — use them against a fixture bridge (see
run_fixture_probe.py), never against production. Without the flag the
read-only groups still run and the write groups report SKIP.

Usage: BRIDGE_TOKEN=<token> python3 contract_probe.py <https-base-url>
Non-fixture probes require HTTPS. Query-token and raw wire checks run only
against the synthetic fixture bridge. Exits 0 when every assertion passes,
1 otherwise. Standard library only.
"""
import hashlib
import http.client
import http.server
import ipaddress
import contextlib
import io
import json
import os
import sqlite3
import sys
import threading
import time
import urllib.error
import urllib.request
from urllib.parse import urlencode, urlsplit

BASE = (sys.argv[1] if len(sys.argv) > 1 else "").rstrip("/")
TOKEN = os.environ.get("BRIDGE_TOKEN", "")
FIXTURE_TOKEN = "fixture+only/encoding?"


def is_fixture_probe(base=None):
    candidate = BASE if base is None else base
    if not candidate or "?" in candidate or "#" in candidate:
        return False
    try:
        target = urlsplit(candidate)
    except ValueError:
        return False
    try:
        is_loopback = bool(
            target.hostname and ipaddress.ip_address(target.hostname).is_loopback
        )
    except ValueError:
        is_loopback = False
    return (
        os.environ.get("BRIDGE_PROBE_FIXTURE") == "1"
        and TOKEN == FIXTURE_TOKEN
        and target.scheme.lower() == "http"
        and is_loopback
    )


FIXTURE_PROBE = is_fixture_probe()


def query_token_path(path, token, fixture_mode):
    """Only create a query-token URL for the synthetic fixture probe."""
    if not fixture_mode or token != FIXTURE_TOKEN:
        return None
    return path + "?" + urlencode({"token": token})


def raw_request_path(base, endpoint):
    prefix = urlsplit(base).path.rstrip("/")
    return prefix + "/" + endpoint.lstrip("/")


def connection_class_for_scheme(scheme):
    if scheme.lower() == "https":
        return http.client.HTTPSConnection
    if scheme.lower() == "http":
        return http.client.HTTPConnection
    raise ValueError("unsupported URL scheme")


def base_url_error(base, fixture_mode):
    if not base:
        return "pass an explicit base URL"
    if "?" in base or "#" in base:
        return "the base URL must not contain a query or fragment"
    try:
        target = urlsplit(base)
        hostname = target.hostname
        target.port
    except ValueError:
        return "the base URL is invalid"
    if not target.netloc or not hostname:
        return "the base URL must include a hostname"
    scheme = target.scheme.lower()
    if scheme not in ("http", "https"):
        return "the base URL must use HTTP or HTTPS"
    if fixture_mode:
        return None if scheme == "http" else "the fixture base must use HTTP"
    if scheme != "https":
        return "configured-token checks require HTTPS"
    return None


def authenticated_transport_allowed(base, fixture_mode):
    return base_url_error(base, fixture_mode) is None


failures = []
total = 0


def check(name, cond, detail=""):
    global total
    total += 1
    print(f"{'PASS' if cond else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""))
    if not cond:
        failures.append(name)


def response_body_error(status, body):
    if status is not None and 300 <= status < 400:
        return f"refused redirect (HTTP status {status})"
    if not body:
        return None
    try:
        parsed = json.loads(body)
    except (TypeError, ValueError):
        return f"response body is not valid JSON (HTTP status {status})"
    if not isinstance(parsed, dict):
        if parsed is None:
            shape = "null"
        elif isinstance(parsed, list):
            shape = "array"
        elif isinstance(parsed, bool):
            shape = "boolean"
        elif isinstance(parsed, (int, float)):
            shape = "number"
        elif isinstance(parsed, str):
            shape = "string"
        else:
            shape = type(parsed).__name__
        return f"response JSON shape {shape}; expected object (HTTP status {status})"
    return None


def checked_response_body(status, body, label):
    error = response_body_error(status, body)
    if error:
        check(label, False, error)
        return ""
    return body


def capture_expected_failures(run):
    global total
    starting_total = total
    starting_failure_count = len(failures)
    output = io.StringIO()
    try:
        with contextlib.redirect_stdout(output):
            result = run()
    except Exception as error:
        result = error
    recorded_failures = failures[starting_failure_count:]
    del failures[starting_failure_count:]
    total = starting_total
    return result, recorded_failures, output.getvalue()


def redirect_safety_check(malformed_location=False):
    forwarded_tokens = []

    class TargetHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            forwarded_tokens.append(self.headers.get("X-Bridge-Token"))
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_message(self, _format, *_args):
            pass

    target = http.server.HTTPServer(("127.0.0.1", 0), TargetHandler)
    target_thread = threading.Thread(target=target.serve_forever, daemon=True)
    target_thread.start()

    class RedirectHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(302)
            location = "https://[" if malformed_location else (
                "http://127.0.0.1:{}/target".format(target.server_port)
            )
            self.send_header(
                "Location",
                location,
            )
            redirect_body = b"<html>redirected</html>"
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(redirect_body)))
            self.end_headers()
            self.wfile.write(redirect_body)

        def log_message(self, _format, *_args):
            pass

    origin = http.server.HTTPServer(("127.0.0.1", 0), RedirectHandler)
    origin_thread = threading.Thread(target=origin.serve_forever, daemon=True)
    origin_thread.start()
    try:
        result, recorded_failures, output = capture_expected_failures(
            lambda: req(
                "GET",
                "/start",
                FIXTURE_TOKEN,
                base="http://127.0.0.1:{}".format(origin.server_port),
            )
        )
        if isinstance(result, Exception):
            return False
        status, _, body = result
        return (
            status == 302
            and body == ""
            and recorded_failures == ["API response"]
            and "refused redirect (HTTP status 302)" in output
            and forwarded_tokens == []
        )
    except OSError:
        return False
    finally:
        origin.shutdown()
        origin.server_close()
        origin_thread.join(timeout=2)
        target.shutdown()
        target.server_close()
        target_thread.join(timeout=2)


def non_object_json_check():
    bodies = [b"[]", b"null", b'"ok"', b"123"]
    shapes = ["array", "null", "string", "number"]

    class ShapeHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            index = int(self.path.rsplit("/", 1)[-1])
            body = bodies[index]
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, _format, *_args):
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), ShapeHandler)
    server_thread = threading.Thread(target=server.serve_forever, daemon=True)
    server_thread.start()
    try:
        results, recorded_failures, output = capture_expected_failures(
            lambda: [
                req(
                    "GET",
                    "/shape/{}".format(index),
                    FIXTURE_TOKEN,
                    base="http://127.0.0.1:{}".format(server.server_port),
                )
                for index in range(len(bodies))
            ]
        )
        if isinstance(results, Exception):
            return False
        return (
            all(status == 200 and body == "" for status, _, body in results)
            and recorded_failures == ["API response"] * len(bodies)
            and all(
                f"response JSON shape {shape}; expected object (HTTP status 200)" in output
                for shape in shapes
            )
        )
    finally:
        server.shutdown()
        server.server_close()
        server_thread.join(timeout=2)


def probe_safety_checks():
    encoded = query_token_path("/api/board", FIXTURE_TOKEN, True)
    check(
        "fixture query token is URL-encoded",
        encoded == "/api/board?token=fixture%2Bonly%2Fencoding%3F",
    )
    check(
        "live query-token URL builder refuses configured tokens",
        query_token_path("/api/board", "configured-token", False) is None,
    )
    check(
        "live checks require explicit HTTPS and a hostname",
        base_url_error("", False) == "pass an explicit base URL"
        and base_url_error("http://127.0.0.1/prefix", False)
        == "configured-token checks require HTTPS"
        and authenticated_transport_allowed("https://localhost/prefix", False),
    )
    check(
        "bare query, fragment, and missing hostname are refused",
        base_url_error("https://localhost/prefix?", False)
        == "the base URL must not contain a query or fragment"
        and base_url_error("https://localhost/prefix#", False)
        == "the base URL must not contain a query or fragment"
        and base_url_error("https:///prefix", False)
        == "the base URL must include a hostname",
    )
    check(
        "malformed IPv6 base is refused without a traceback",
        not is_fixture_probe("https://[::")
        and base_url_error("https://[::", False) == "the base URL is invalid",
    )
    check(
        "raw request target preserves HTTPS and path prefix",
        raw_request_path("https://localhost/prefix/", "/api/tasks")
        == "/prefix/api/tasks"
        and connection_class_for_scheme("https") is http.client.HTTPSConnection,
    )
    class BrokenConnection:
        def putrequest(self, *_args):
            pass

        def putheader(self, *_args):
            pass

        def endheaders(self):
            pass

        def getresponse(self):
            raise http.client.BadStatusLine("fixture status")

        def close(self):
            pass

    failed_status, failed_body = raw_content_length_exchange(
        BrokenConnection(), "/api/tasks", FIXTURE_TOKEN, 1)
    check(
        "raw HTTP protocol errors become failed checks",
        failed_status is None and failed_body == "",
    )
    if FIXTURE_PROBE:
        check(
            "HTML redirect uses the real probe path and reports status without forwarding the token",
            redirect_safety_check(),
        )
        check(
            "malformed redirect location fails cleanly without forwarding the token",
            redirect_safety_check(malformed_location=True),
        )
        check("valid non-object JSON shapes fail cleanly before caller decoding",
              non_object_json_check())
    else:
        print("SKIP  fixture-only authenticated redirect check")


def req(method, path, token=None, body=None, headers=None, base=None):
    request_base = BASE if base is None else base
    status, response_headers, body_text = request_at_base(
        method, path, token, body, headers, request_base)
    return (
        status,
        response_headers,
        checked_response_body(status, body_text, "API response"),
    )


class RefuseRedirectHandler(urllib.request.HTTPRedirectHandler):
    def _refuse_redirect(self, req, fp, code, msg, headers):
        raise urllib.error.HTTPError(req.full_url, code, msg, headers, fp)

    http_error_301 = _refuse_redirect
    http_error_302 = _refuse_redirect
    http_error_303 = _refuse_redirect
    http_error_307 = _refuse_redirect
    http_error_308 = _refuse_redirect

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


NO_REDIRECT_OPENER = urllib.request.build_opener(RefuseRedirectHandler)


def request_at_base(method, path, token=None, body=None, headers=None, base=None):
    data = None
    request_base = (BASE if base is None else base).rstrip("/")
    r = urllib.request.Request(request_base + path, method=method)
    if body is not None:
        data = json.dumps(body).encode()
        r = urllib.request.Request(request_base + path, data=data, method=method)
        r.add_header("Content-Type", "application/json")
    if token:
        r.add_header("X-Bridge-Token", token)
    for name, value in (headers or {}).items():
        r.add_header(name, value)
    try:
        with NO_REDIRECT_OPENER.open(r, timeout=15) as resp:
            return resp.status, resp.headers, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode("utf-8", "replace")


def raw_content_length_exchange(connection, request_target, token, value):
    try:
        connection.putrequest("POST", request_target)
        connection.putheader("X-Bridge-Token", token)
        connection.putheader("Content-Type", "application/json")
        connection.putheader("Content-Length", str(value))
        connection.endheaders()
        response = connection.getresponse()
        body = response.read().decode("utf-8", "replace")
        return response.status, body
    except (OSError, TimeoutError, http.client.HTTPException):
        return None, ""
    finally:
        connection.close()


def raw_content_length_request(value):
    """Send no body, so an over-cap read must return promptly instead of waiting."""
    if not FIXTURE_PROBE:
        return None, ""
    target = urlsplit(BASE)
    try:
        connection_type = connection_class_for_scheme(target.scheme)
    except ValueError:
        return None, ""
    connection = connection_type(target.hostname, target.port, timeout=2)
    status, body = raw_content_length_exchange(
        connection, raw_request_path(BASE, "/api/tasks"), TOKEN, value)
    return status, checked_response_body(status, body, "raw wire response")


def board_tasks(token):
    _, _, body = req("GET", "/api/board", token)
    return (json.loads(body) if body else {}).get("tasks") or []


def board_task(token, task_id):
    for t in board_tasks(token):
        if t.get("id") == task_id:
            return t
    return None


def fixture_dispatch_count():
    path = os.environ.get("FIXTURE_DISPATCH_LOG")
    if not path:
        return -1
    try:
        with open(path, encoding="utf-8") as log:
            return sum(1 for line in log if line.strip() == "dispatch")
    except FileNotFoundError:
        return 0


probe_safety_checks()

if not BASE:
    print("FAIL  pass an explicit HTTPS base URL for a live probe; use run_fixture_probe.py for local checks")
    sys.exit(1)

if not TOKEN:
    print("FAIL  BRIDGE_TOKEN env var is required")
    sys.exit(1)

base_error = base_url_error(BASE, FIXTURE_PROBE)
if base_error:
    print(f"FAIL  {base_error}; no token was sent")
    sys.exit(1)

status, headers, body = req("GET", "/api/health")
data = json.loads(body) if body else {}
check("health is public 200", status == 200, f"got {status}")
check("health body ok + counts", data.get("ok") is True and isinstance(data.get("counts"), dict))
check("health reports an integer protocol_version of at least 1",
      type(data.get("protocol_version")) is int and data["protocol_version"] >= 1,
      f"got {data.get('protocol_version')!r}")

check("health lists what can be done to a task",
      {"comment", "unblock", "approve", "send-back"}
      <= set(data.get("task_verbs") or []),
      f"got {data.get('task_verbs')!r}")

status, _, _ = req("GET", "/api/board")
check("board anonymous is 401", status == 401, f"got {status}")

status, _, body = req("GET", "/api/board", TOKEN)
data = json.loads(body) if body else {}
check("board with token is 200", status == 200, f"got {status}")
check("board body has tasks + status_order",
      isinstance(data.get("tasks"), list) and isinstance(data.get("status_order"), list))

if FIXTURE_PROBE:
    query_path = query_token_path("/api/board", TOKEN, True)
    status, _, body = req("GET", query_path)
    data = json.loads(body) if body else {}
    # Header-only contract: a correct token placed in the URL must not
    # authenticate, and the refusal must not hand back any board data.
    check("fixture board with only a query token is 401",
          status == 401 and "tasks" not in data, f"got {status}")
else:
    print("SKIP  fixture-only query-token wire check")

# The bridge caps JSON bodies at 1 MiB. Raw wire checks are fixture-only so
# configured tokens are never sent over HTTP to a non-fixture target.
if FIXTURE_PROBE:
    for label, length in (
        ("over-cap", 1_048_577),
        ("negative", -1),
        ("invalid", "not-a-length"),
    ):
        status, body = raw_content_length_request(length)
        data = json.loads(body) if body else {}
        check(
            f"{label} Content-Length returns invalid-body 400 promptly",
            status == 400 and data.get("error") == "invalid JSON body",
            f"got {status if status is not None else 'timeout'}",
        )
else:
    print("SKIP  fixture-only raw Content-Length checks")

status, headers, _ = req("OPTIONS", "/api/board")
check("preflight is 204", status == 204, f"got {status}")
check("preflight CORS headers",
      headers.get("Access-Control-Allow-Origin") == "*"
      and "X-Bridge-Token" in (headers.get("Access-Control-Allow-Headers") or "")
      and "Idempotency-Key" in (headers.get("Access-Control-Allow-Headers") or "")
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
agents_by_profile = {
    row.get("profile"): row for row in data.get("agents", [])
    if isinstance(row, dict)
}
check("agents with token is 200 + list",
      status == 200 and isinstance(data.get("agents"), list),
      f"got {status}")
default_agent = agents_by_profile.get("default", {})
check("agent run counts and last-active fields stay unchanged",
      {key: default_agent.get(key) for key in
       ("runs", "done", "failed", "last_active")}
      == {"runs": 5, "done": 3, "failed": 0, "last_active": 7})
check("running profile reports its running task",
      default_agent.get("state") == "working"
      and default_agent.get("recent_task")
      == {"id": "t_running1", "status": "running"}
      and "idle_since" not in default_agent)
blocked_agent = agents_by_profile.get("blocked-agent", {})
check("blocked latest task reports blocked",
      blocked_agent.get("state") == "blocked"
      and blocked_agent.get("recent_task")
      == {"id": "t_blocked1", "status": "blocked"}
      and "idle_since" not in blocked_agent)
finished_agent = agents_by_profile.get("finished-agent", {})
check("finished profile reports idle since its last activity",
      finished_agent.get("state") == "idle"
      and finished_agent.get("idle_since") == 11
      and finished_agent.get("idle_since") == finished_agent.get("last_active")
      and finished_agent.get("recent_task")
      == {"id": "t_finished1", "status": "done"})
check("agent profiles still come only from recorded runs",
      set(agents_by_profile) == {"default", "blocked-agent", "finished-agent"})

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

# Phase 3 (deliverable 18): board-level events feed + outputs routes
# (read-only, token-gated).
status, _, _ = req("GET", "/api/events")
check("events feed anonymous is 401", status == 401, f"got {status}")

status, _, body = req("GET", "/api/events?limit=5", TOKEN)
data = json.loads(body) if body else {}
evs = data.get("events") or []
check("events feed is 200 + rows carry task title/status",
      status == 200 and isinstance(data.get("events"), list)
      and all("task_title" in e and "task_status" in e for e in evs),
      f"got {status}")
check("events feed honors limit", len(evs) <= 5)

status, _, _ = req("GET", "/api/outputs")
check("board outputs anonymous is 401", status == 401, f"got {status}")

status, _, body = req("GET", "/api/outputs", TOKEN)
data = json.loads(body) if body else {}
check("board outputs is 200 + list",
      status == 200 and isinstance(data.get("outputs"), list), f"got {status}")

if tasks:
    tid0 = tasks[0]["id"]
    status, _, _ = req("GET", f"/api/task/{tid0}/outputs")
    check("task outputs anonymous is 401", status == 401, f"got {status}")
    status, _, body = req("GET", f"/api/task/{tid0}/outputs", TOKEN)
    data = json.loads(body) if body else {}
    check("task outputs is 200 + list",
          status == 200 and isinstance(data.get("outputs"), list), f"got {status}")
    status, _, _ = req("GET", f"/api/task/{tid0}/outputs/bogus:1", TOKEN)
    check("unknown output id is 404", status == 404, f"got {status}")

status, _, _ = req("GET", "/api/task/no-such-task-id/outputs", TOKEN)
check("outputs of unknown task is 404", status == 404, f"got {status}")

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

    # Answers to finished work that waits in review.
    status, _, _ = req("POST", "/api/tasks/t_review1/approve", body={})
    check("approve anonymous is 401", status == 401, f"got {status}")
    status, _, _ = req("POST", "/api/tasks/no-such-task-id/approve", TOKEN, {})
    check("approve on unknown task id is 404", status == 404, f"got {status}")
    status, _, body = req("POST", "/api/tasks/t_review1/approve", TOKEN,
                          {"text": "probe approval"})
    data = json.loads(body) if body else {}
    check("approve finishes a task in review",
          status == 200 and data.get("ok") is True
          and data.get("comment_saved") is True
          and (board_task(TOKEN, "t_review1") or {}).get("status") == "done",
          f"got {status} {data}")
    _, _, body = req("GET", "/api/task/t_review1/comments", TOKEN)
    comments = (json.loads(body) if body else {}).get("comments") or []
    check("the approval note is on the task",
          any("probe approval" in str(v) for c in comments for v in c.values()))
    status, _, _ = req("POST", "/api/tasks/t_review1/approve", TOKEN, {"text": "again"})
    _, _, body = req("GET", "/api/task/t_review1/comments", TOKEN)
    after = (json.loads(body) if body else {}).get("comments") or []
    check("approving a task that left review is 409 and writes nothing",
          status == 409 and len(after) == len(comments), f"got {status}")
    status, _, _ = req("POST", "/api/tasks/t_review2/send-back", TOKEN, {})
    check("send-back without a reason is 400", status == 400, f"got {status}")
    status, _, body = req("POST", "/api/tasks/t_review2/send-back", TOKEN,
                          {"text": "probe change request"})
    data = json.loads(body) if body else {}
    check("send-back returns a task in review to its agent",
          status == 200 and data.get("ok") is True
          and (board_task(TOKEN, "t_review2") or {}).get("status") == "ready",
          f"got {status} {data}")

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
    status, _, body = req("POST", "/api/dispatch", TOKEN)
    data = json.loads(body) if body else {}
    check("fixture dispatch pass runs without an idempotency key",
          status == 200 and data.get("ok") is True
          and set(data) == {"ok", "output"}
          and fixture_dispatch_count() == 1,
          f"status {status}, calls {fixture_dispatch_count()}")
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

    dispatch_key = "fixture-dispatch-key-1"
    status, _, _ = req(
        "POST", "/api/dispatch", headers={"Idempotency-Key": dispatch_key})
    check("dispatch with a key is unauthorized before dedupe",
          status == 401 and fixture_dispatch_count() == 1,
          f"status {status}, calls {fixture_dispatch_count()}")
    status, _, _ = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": "not/a/valid/key"})
    check("malformed dispatch key is rejected without running dispatch",
          status == 400 and fixture_dispatch_count() == 1,
          f"status {status}, calls {fixture_dispatch_count()}")
    status, _, _ = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": "k" * 129})
    check("overlong dispatch key is rejected without running dispatch",
          status == 400 and fixture_dispatch_count() == 1,
          f"status {status}, calls {fixture_dispatch_count()}")

    status, _, body = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": dispatch_key})
    first_keyed = json.loads(body) if body else {}
    check("first keyed dispatch runs once",
          status == 200 and first_keyed.get("ok") is True
          and first_keyed.get("idempotent_replay") is False
          and fixture_dispatch_count() == 2,
          f"status {status}, calls {fixture_dispatch_count()}")
    status, _, body = req(
        "POST", "/api/dispatch",
        headers={"Idempotency-Key": dispatch_key})
    unauthorized_replay = json.loads(body) if body else {}
    check("authorization is required before reading an existing replay",
          status == 401
          and "idempotent_replay" not in unauthorized_replay
          and fixture_dispatch_count() == 2,
          f"status {status}, calls {fixture_dispatch_count()}")
    status, _, body = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": dispatch_key})
    replayed = json.loads(body) if body else {}
    check("same-key replay returns cached result without dispatching",
          status == 200 and replayed.get("ok") is True
          and replayed.get("idempotent_replay") is True
          and replayed.get("output") == first_keyed.get("output")
          and fixture_dispatch_count() == 2,
          f"status {status}, calls {fixture_dispatch_count()}")

    status, _, body = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": "fixture-dispatch-key-2"})
    different_key = json.loads(body) if body else {}
    check("different key runs a separate dispatch",
          status == 200 and different_key.get("idempotent_replay") is False
          and fixture_dispatch_count() == 3,
          f"status {status}, calls {fixture_dispatch_count()}")

    expired_key = "fixture-dispatch-expired"
    status, _, body = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": expired_key})
    expired_first = json.loads(body) if body else {}
    expired_first_status = status
    expired_first_calls = fixture_dispatch_count()
    expired_hash = hashlib.sha256(expired_key.encode("ascii")).hexdigest()
    state_path = os.environ["BRIDGE_PUSH_DB"]
    with sqlite3.connect(state_path) as con:
        con.execute(
            "UPDATE dispatch_idempotency SET expires_at = 0"
            " WHERE key_hash = ?", (expired_hash,))
        con.commit()
    status, _, body = req(
        "POST", "/api/dispatch", TOKEN,
        headers={"Idempotency-Key": expired_key})
    expired_replay = json.loads(body) if body else {}
    check("expired key starts a new dispatch window",
          expired_first_status == 200 and expired_first_calls == 4
          and status == 200 and expired_first.get("idempotent_replay") is False
          and expired_replay.get("idempotent_replay") is False
          and fixture_dispatch_count() == 5,
          f"status {status}, calls {fixture_dispatch_count()}")

    status, _, body = req("POST", "/api/dispatch", TOKEN)
    no_key_again = json.loads(body) if body else {}
    check("calls without a key still dispatch every time",
          status == 200 and no_key_again.get("ok") is True
          and set(no_key_again) == {"ok", "output"}
          and fixture_dispatch_count() == 6,
          f"status {status}, calls {fixture_dispatch_count()}")

    with sqlite3.connect(os.environ["BRIDGE_PUSH_DB"]) as con:
        state_table = con.execute(
            "SELECT 1 FROM sqlite_master WHERE type = 'table'"
            " AND name = 'dispatch_idempotency'").fetchone()
    with sqlite3.connect(
            f"file:{os.environ['BRIDGE_DB']}?mode=ro", uri=True) as con:
        board_table = con.execute(
            "SELECT 1 FROM sqlite_master WHERE type = 'table'"
            " AND name = 'dispatch_idempotency'").fetchone()
    check("dispatch replay records stay in bridge-owned state",
          state_table is not None and board_table is None)
else:
    print("SKIP  write-endpoint probes (set BRIDGE_PROBE_WRITES=1 against a fixture bridge)")

# Phase 3 fixture cases (deliverable 18 SS2): outputs content and the
# safety rules, against the fixture's seeded output tree. Read-only
# GETs, but the seeds only exist on a fixture bridge, so this group
# rides the same flag as the write probes.
if os.environ.get("BRIDGE_PROBE_WRITES") == "1":
    def task_outputs(tid):
        _, _, b = req("GET", f"/api/task/{tid}/outputs", TOKEN)
        return (json.loads(b) if b else {}).get("outputs") or []

    def by_title(items, title):
        return next((it for it in items if it.get("title") == title), None)

    def content_of(tid, oid):
        return req("GET", f"/api/task/{tid}/outputs/{oid}", TOKEN)

    seed_items = task_outputs("t_seed0001")
    check("seed task outputs cover file + text + attachment + log kinds",
          any(it["kind"] == "file" for it in seed_items)
          and any(it["kind"] == "text" for it in seed_items)
          and any(it["kind"] == "attachment" for it in seed_items)
          and any(it["kind"] == "log" for it in seed_items))

    rep = by_title(seed_items, "report.txt")
    check("present artifact lists available",
          bool(rep) and rep.get("available") is True)
    mis = by_title(seed_items, "nope.txt")
    check("missing artifact lists unavailable",
          bool(mis) and mis.get("available") is False)

    status, _, body = content_of("t_seed0001", rep["id"])
    data = json.loads(body) if body else {}
    check("artifact content is served",
          status == 200 and "fixture report body" in (data.get("content") or ""),
          f"got {status}")
    check("small artifact is not truncated", data.get("truncated") is False)

    status, _, _ = content_of("t_seed0001", mis["id"])
    check("missing recorded file is 410", status == 410, f"got {status}")

    out_it = by_title(seed_items, "outside.txt")
    status, _, _ = content_of("t_seed0001", out_it["id"])
    check("out-of-roots artifact is refused 403", status == 403, f"got {status}")

    env_it = by_title(seed_items, ".env")
    status, _, _ = content_of("t_seed0001", env_it["id"])
    check("never-served name (.env) is refused 403", status == 403,
          f"got {status}")

    cfg_it = by_title(seed_items, "config.yaml")
    status, _, _ = content_of("t_seed0001", cfg_it["id"])
    check("agent config file is refused 403", status == 403, f"got {status}")

    # Widened roots (Dec 9, 2026 decision): the team tree is an
    # allowed agent work area; the profile root is not a root; the
    # never-served set still applies inside a widened root.
    ev_it = by_title(seed_items, "evidence.txt")
    check("widened-root artifact lists available",
          bool(ev_it) and ev_it.get("available") is True)
    status, _, body = content_of("t_seed0001", ev_it["id"])
    data = json.loads(body) if body else {}
    check("artifact under a widened root is served",
          status == 200 and "fixture evidence body" in (data.get("content") or ""),
          f"got {status}")

    cfgs = [it for it in seed_items if it.get("title") == "config.yaml"]
    cfg_statuses = [content_of("t_seed0001", it["id"])[0] for it in cfgs]
    check("never-served name is refused inside a widened root too",
          len(cfgs) == 2 and all(s == 403 for s in cfg_statuses),
          f"got {cfg_statuses}")

    loose_it = by_title(seed_items, "loose.txt")
    status, _, _ = content_of("t_seed0001", loose_it["id"])
    check("profile-root artifact stays refused 403", status == 403,
          f"got {status}")

    link2_it = by_title(seed_items, "link_out2.txt")
    if link2_it:
        status, _, _ = content_of("t_seed0001", link2_it["id"])
        check("symlink escaping a widened root is refused 403",
              status == 403, f"got {status}")

    link_it = by_title(seed_items, "link_out.txt")
    if link_it:
        status, _, _ = content_of("t_seed0001", link_it["id"])
        check("symlink escaping the roots is refused 403", status == 403,
              f"got {status}")

    html_it = by_title(seed_items, "page.html")
    status, _, body = content_of("t_seed0001", html_it["id"])
    data = json.loads(body) if body else {}
    check("HTML artifact is served as text/plain",
          status == 200
          and (data.get("output") or {}).get("content_type") == "text/plain"
          and "<html>" in (data.get("content") or ""), f"got {status}")

    bin_it = by_title(seed_items, "blob.bin")
    status, _, body = content_of("t_seed0001", bin_it["id"])
    data = json.loads(body) if body else {}
    check("binary artifact is metadata-only",
          status == 200 and data.get("metadata_only") is True
          and data.get("content") is None, f"got {status}")

    big_it = by_title(seed_items, "big.txt")
    status, _, body = content_of("t_seed0001", big_it["id"])
    data = json.loads(body) if body else {}
    check("oversize text truncates at the 1 MB cap with the marker",
          status == 200 and data.get("truncated") is True
          and len((data.get("content") or "").encode()) <= 1024 * 1024,
          f"got {status}")

    sums = [it for it in seed_items if it["kind"] == "text"]
    found_summary = False
    big_sum = None
    for it in sums:
        s2, _, b2 = content_of("t_seed0001", it["id"])
        d2 = json.loads(b2) if b2 else {}
        if "Second run summary only" in (d2.get("content") or ""):
            found_summary = True
        if d2.get("preview_truncated"):
            big_sum = d2
    check("summary-only run yields its text output", found_summary)
    check("oversize summary truncates the preview at 64 KB only",
          big_sum is not None
          and len((big_sum.get("preview") or "").encode()) == 65536
          and big_sum.get("truncated") is False)

    log_it = next((it for it in seed_items if it["kind"] == "log"), None)
    status, _, body = content_of("t_seed0001", log_it["id"])
    data = json.loads(body) if body else {}
    check("run log content is served",
          status == 200 and "log line 3" in (data.get("content") or ""),
          f"got {status}")

    att_it = next((it for it in seed_items if it["kind"] == "attachment"), None)
    status, _, body = content_of("t_seed0001", att_it["id"])
    data = json.loads(body) if body else {}
    check("attachment content is served from the store record",
          status == 200 and "attachment body" in (data.get("content") or ""),
          f"got {status}")

    status, _, _ = content_of("t_running1", rep["id"])
    check("an output id under another task is 404", status == 404,
          f"got {status}")

    run_items = task_outputs("t_running1")
    check("task without attachments gets an honest empty attachment leg",
          not any(it["kind"] == "attachment" for it in run_items))

    _, _, body = req("GET", "/api/outputs?limit=2", TOKEN)
    data = json.loads(body) if body else {}
    page1 = data.get("outputs") or []
    nb = data.get("next_before")
    check("board outputs paginate with a cursor",
          len(page1) == 2 and bool(nb))
    _, _, body = req("GET", f"/api/outputs?limit=2&before={nb}", TOKEN)
    data2 = json.loads(body) if body else {}
    page2 = data2.get("outputs") or []
    check("second outputs page does not repeat the first",
          bool(page2)
          and not ({it["id"] for it in page1} & {it["id"] for it in page2}))

    _, _, body = req("GET", "/api/events?limit=1", TOKEN)
    d1 = json.loads(body) if body else {}
    ev1 = (d1.get("events") or [{}])[0]
    _, _, body = req("GET", f"/api/events?limit=1&before={d1.get('next_before')}", TOKEN)
    d2 = json.loads(body) if body else {}
    ev2 = (d2.get("events") or [{}])[0]
    check("events feed cursor advances",
          bool(ev1.get("id")) and bool(ev2.get("id"))
          and ev1["id"] != ev2["id"])

# Native push registration (bridge-owned store; fixture bridges only).
if os.environ.get("BRIDGE_PROBE_WRITES") == "1":
    native_push_path = "/api/push/subscription"
    fake_device_token = "a1" * 32
    native_topic = "com.fixture.missioncontrol"
    native_preferences = {
        "finished": True,
        "stuck": True,
        "needs_approval": False,
        "failed": True,
        "time_sensitive_approval": False,
    }
    native_registration = {
        "device_token": fake_device_token,
        "platform": "ios",
        "topic": native_topic,
        "preferences": native_preferences,
        "show_task_names": False,
    }
    native_removal = {
        "device_token": fake_device_token,
        "platform": "ios",
        "topic": native_topic,
    }

    status, _, _ = req("PUT", native_push_path, body=[])
    check("native push PUT anonymous rejected before body validation",
          status == 401, f"got {status}")
    status, _, _ = req("DELETE", native_push_path, body=native_removal)
    check("native push DELETE anonymous is 401", status == 401, f"got {status}")
    if FIXTURE_PROBE:
        invalid_query = native_push_path + "?" + urlencode(
            {"token": "synthetic-invalid-token"})
        status, _, _ = req(
            "PUT", invalid_query, body=native_registration)
        check("native push rejects URL token", status == 400, f"got {status}")
    else:
        print("SKIP  fixture-only native push URL-token check")

    status, _, body = req(
        "PUT", native_push_path, TOKEN, native_registration)
    data = json.loads(body) if body else {}
    check("native push registration returns the required response",
          status == 200 and data.get("registered") is True
          and set(data) == {"registered", "sending"}
          and type(data["sending"]) is bool, f"got {status}")

    updated_preferences = {
        "finished": False,
        "stuck": False,
        "needs_approval": True,
        "failed": False,
        "time_sensitive_approval": True,
    }
    updated_registration = {
        **native_registration,
        "preferences": updated_preferences,
        "show_task_names": True,
    }
    status, _, body = req(
        "PUT", native_push_path, TOKEN, updated_registration)
    data = json.loads(body) if body else {}
    check("native push repeat PUT updates the existing record",
          status == 200 and data.get("registered") is True
          and set(data) == {"registered", "sending"}
          and type(data["sending"]) is bool, f"got {status}")

    push_db = os.environ.get("BRIDGE_PUSH_DB") or os.path.join(
        os.path.dirname(os.environ.get("BRIDGE_DB", "")), "bridge-push.db")
    try:
        with sqlite3.connect(f"file:{push_db}?mode=ro", uri=True) as con:
            row = con.execute(
                "SELECT preferences_json, show_task_names FROM"
                " native_push_subscriptions WHERE device_token = ?"
                " AND platform = ? AND topic = ?",
                (fake_device_token, "ios", native_topic)).fetchone()
            row_count = con.execute(
                "SELECT COUNT(*) FROM native_push_subscriptions"
                " WHERE device_token = ? AND platform = ? AND topic = ?",
                (fake_device_token, "ios", native_topic)).fetchone()[0]
        stored_preferences = json.loads(row[0]) if row else None
        stored_show_task_names = bool(row[1]) if row else None
    except sqlite3.Error:
        stored_preferences = None
        stored_show_task_names = None
        row_count = 0
    check("native push preferences and task-name choice persist",
          stored_preferences == updated_preferences
          and stored_show_task_names is True and row_count == 1)

    try:
        with sqlite3.connect(
                f"file:{os.environ.get('BRIDGE_DB', '')}?mode=ro",
                uri=True) as con:
            kanban_native_table = con.execute(
                "SELECT 1 FROM sqlite_master WHERE type = 'table'"
                " AND name = 'native_push_subscriptions'").fetchone()
    except sqlite3.Error:
        kanban_native_table = None
    check("native push records stay out of the kanban store",
          kanban_native_table is None)

    for label, bad_registration in (
            ("rejects invalid platform", {
                **native_registration, "platform": "android"}),
            ("rejects malformed preferences", {
                **native_registration,
                "preferences": {**native_preferences, "finished": "yes"}}),
            ("rejects missing preference choice", {
                **native_registration,
                "preferences": {"finished": True}}),
            ("rejects non-boolean task-name choice", {
                **native_registration, "show_task_names": 1}),
            ("rejects overlong device token", {
                **native_registration, "device_token": "a1" * 257}),
            ("rejects non-object JSON body", [])):
        status, _, _ = req(
            "PUT", native_push_path, TOKEN, bad_registration)
        check(f"native push {label}", status == 400, f"got {status}")

    status, _, body = req(
        "DELETE", native_push_path, TOKEN, native_removal)
    data = json.loads(body) if body else {}
    check("native push DELETE returns the required response",
          status == 200 and data == {"registered": False}, f"got {status}")
    try:
        with sqlite3.connect(f"file:{push_db}?mode=ro", uri=True) as con:
            remaining = con.execute(
                "SELECT COUNT(*) FROM native_push_subscriptions"
                " WHERE device_token = ? AND platform = ? AND topic = ?",
                (fake_device_token, "ios", native_topic)).fetchone()[0]
    except sqlite3.Error:
        remaining = -1
    check("native push DELETE removes the stored record", remaining == 0)
    status, _, body = req(
        "DELETE", native_push_path, TOKEN, native_removal)
    data = json.loads(body) if body else {}
    check("native push repeated DELETE is idempotent",
          status == 200 and data == {"registered": False}, f"got {status}")

print(f"\n{total - len(failures)}/{total} checks green" if not failures else f"\nFAILED: {failures}")
sys.exit(1 if failures else 0)
