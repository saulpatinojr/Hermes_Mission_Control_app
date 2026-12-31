import base64, binascii, hashlib, json, os, re, shutil, sqlite3, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, unquote

try:
    from settings import SettingsError, resolve_settings
except ImportError:
    try:
        from .settings import SettingsError, resolve_settings
    except ImportError:
        # The bridge is copied to its host by hand. Say what is missing in
        # plain words instead of ending in an import traceback.
        print("Configuration error: settings.py must be deployed beside "
              "bridge.py.", file=sys.stderr, flush=True)
        raise SystemExit(2)

try:
    SETTINGS = resolve_settings()
except SettingsError as exc:
    print("Configuration error: {}".format(exc), file=sys.stderr, flush=True)
    raise SystemExit(2)

HOME = SETTINGS["home"]
DB = SETTINGS["database_path"]
TOKEN = os.environ.get("BRIDGE_TOKEN", "")
PAIRING_DB = os.environ.get("BRIDGE_PAIRING_DB", "").strip()
try:
    import pairing as _pairing
except ImportError:
    try:
        from . import pairing as _pairing
    except ImportError:
        _pairing = None
# Optional too: a host with only bridge.py and settings.py still serves the
# board. It just can't take notification registrations.
try:
    import native_push_apns as _native_push
    import native_push_sender as _native_push_store
except ImportError:
    try:
        from . import native_push_apns as _native_push
        from . import native_push_sender as _native_push_store
    except ImportError:
        _native_push = _native_push_store = None
# 1 MiB leaves ample room for long task/comment text and JSON overhead while
# keeping ordinary write requests far below an unbounded read.
MAX_JSON_BODY_BYTES = 1_048_576
PORT = SETTINGS["port"]
STATUS_ORDER = ["triage", "todo", "ready", "running", "blocked", "review", "done", "archived"]

# ---------------------------------------------------------------- Phase 4
# Environment identity (deliverable 19 SS3.6): operator-set labels from
# the environment or settings file, served additively in /api/health and
# shown on the built-in board page so the app can verify it is talking
# to the environment the user selected. All three variables are
# optional; when none is set the bridge reports NO identity — absence
# is honest, never a fabricated default. Labels only: names and roles
# are operator-chosen, not secrets, and nothing else about the host's
# configuration is exposed.

ENV_ID = SETTINGS["identity"]["id"]
ENV_NAME = SETTINGS["identity"]["name"]
ENV_ROLE = SETTINGS["identity"]["role"]

def environment_identity():
    if not (ENV_ID or ENV_NAME or ENV_ROLE):
        return None
    return {"id": ENV_ID, "name": ENV_NAME, "role": ENV_ROLE}

# The contract version this bridge speaks, served in /api/health so a
# client can tell, before it authenticates, whether the bridge it reached
# is older or newer than the one it was built for. It is a single integer:
# raise it by one whenever a change would break a client written for the
# previous value (a route or field removed, an auth form dropped, a meaning
# changed). Additive changes do not raise it. Version 1 is the header-only
# contract: no token in any URL and no HTML page.
PROTOCOL_VERSION = 1

# What this bridge can do to an existing task, served in /api/health so an
# app can offer only the answers the bridge it reached understands. A bridge
# that predates this list has everything except the two review answers.
TASK_VERBS = ("comment", "block", "unblock", "assign", "archive", "stop",
              "approve", "send-back")

def health_payload(counts):
    payload = {"ok": True, "service": "mission-control-bridge",
               "protocol_version": PROTOCOL_VERSION,
               "task_verbs": list(TASK_VERBS),
               "counts": counts}
    ident = environment_identity()
    if ident is not None:
        payload["environment"] = ident
    return payload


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

# ---------------------------------------------------------------- Phase 3
# Outputs + board-level events (deliverable 18). Read-only throughout.
# File access is driven entirely by store records: a request names an
# output id, never a filesystem location, and the id resolves
# server-side to the path the store recorded for that task (design
# SS2 rule 1). The default roots are the kanban store's own directories;
# optional agent work areas are resolved from the environment or the
# settings file.

LOG_ROOT = SETTINGS["log_root"]
WORKSPACES_ROOT = SETTINGS["workspaces_root"]
ATTACH_ROOT = SETTINGS["attachment_root"]
USER_HOME = SETTINGS["profile_home"]
AGENT_ROOTS = SETTINGS["extra_roots"]
CONTENT_ROOTS = SETTINGS["content_roots"]
PREVIEW_CAP = 64 * 1024
CONTENT_CAP = 1024 * 1024

EXT_TYPES = {
    ".txt": "text/plain", ".md": "text/markdown", ".log": "text/plain",
    ".json": "application/json", ".csv": "text/csv", ".xml": "application/xml",
    ".yaml": "application/yaml", ".yml": "application/yaml",
    ".html": "text/plain", ".htm": "text/plain",  # served as text, never rendered (rule 4)
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".gif": "image/gif", ".pdf": "application/pdf", ".zip": "application/zip",
}
TEXT_EXTS = {".txt", ".md", ".markdown", ".log", ".json", ".csv", ".tsv",
             ".xml", ".html", ".htm", ".yaml", ".yml", ".toml", ".ini",
             ".cfg", ".py", ".js", ".ts", ".jsx", ".tsx", ".css", ".sh",
             ".ps1", ".sql", ".diff", ".patch"}
TEXT_TYPES = {"application/json", "application/xml", "application/yaml",
              "application/javascript"}

# Never-served set (design SS2 rule 3), checked on the canonical path
# AFTER confinement: credential/secret material, agent configuration
# files, and anything under credential/vault directories.
DENY_NAMES = {".env", "credentials", "credentials.json", ".netrc",
              "id_rsa", "id_ed25519", "id_dsa", "id_ecdsa",
              "config.yaml", "config.yml", "auth.json"}
DENY_SUFFIXES = (".key", ".pem", ".pfx", ".p12", ".keystore", ".kdbx")
DENY_SEGMENTS = {".ssh", ".aws", ".gnupg", ".azure",
                 "credentials", ".credentials", "vault", ".vault"}

def board_events(limit, before):
    """Board-level event feed (deliverable 18 SS4.1): the same audit
    trail as the per-task route, across all tasks, newest first, with
    the owning task's title/status joined in — the notification
    derivation input. Cursor pagination identical to task_events."""
    limit = max(1, min(limit, 500))
    con = _con()
    sql = ("SELECT e.*, t.title AS task_title, t.status AS task_status "
           "FROM task_events e LEFT JOIN tasks t ON t.id = e.task_id")
    if before is not None:
        rows = [dict(r) for r in con.execute(
            sql + " WHERE e.id < ? ORDER BY e.id DESC LIMIT ?", (before, limit))]
    else:
        rows = [dict(r) for r in con.execute(
            sql + " ORDER BY e.id DESC LIMIT ?", (limit,))]
    con.close()
    for r in rows:
        try:
            r["payload"] = json.loads(r["payload"]) if r.get("payload") else None
        except (ValueError, TypeError):
            pass
    next_before = rows[-1]["id"] if len(rows) == limit else None
    return {"events": rows, "next_before": next_before}

def _ts(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return 0.0

def _parse_meta(raw):
    if isinstance(raw, dict):
        return raw
    if isinstance(raw, str) and raw:
        try:
            m = json.loads(raw)
            return m if isinstance(m, dict) else {}
        except ValueError:
            return {}
    return {}

def _infer_type(path):
    return EXT_TYPES.get(os.path.splitext(path or "")[1].lower(),
                         "application/octet-stream")

def _is_textual(content_type, path):
    if (content_type or "").startswith("text/") or content_type in TEXT_TYPES:
        return True
    return os.path.splitext(path or "")[1].lower() in TEXT_EXTS

def _run_text(run, meta):
    """The run's composed text output (design SS1 source #2): summary,
    worker output and error text. A single source is served verbatim;
    several are sectioned. Empty string when the run recorded none."""
    parts = []
    if run.get("summary"):
        parts.append(("Summary", run["summary"]))
    wo = meta.get("worker_output")
    if isinstance(wo, str) and wo:
        parts.append(("Worker output", wo))
    if run.get("error"):
        parts.append(("Error", run["error"]))
    if not parts:
        return ""
    if len(parts) == 1:
        return parts[0][1]
    return "\n\n".join(f"## {h}\n{t}" for h, t in parts)

def _run_output_items(task, run):
    """Output items recorded on one run: artifact files from the run
    metadata (source #1) plus the run's text output (source #2)."""
    items = []
    meta = _parse_meta(run.get("metadata"))
    created = run.get("ended_at") or run.get("started_at")
    arts = meta.get("artifacts")
    if isinstance(arts, list):
        for i, a in enumerate(arts):
            if not isinstance(a, str) or not a:
                continue
            exists = os.path.isfile(a)
            items.append({
                "id": f"art:{run['id']}:{i}",
                "task_id": task["id"], "run_id": run["id"],
                "title": os.path.basename(a) or a,
                "kind": "file",
                "content_type": _infer_type(a),
                "size": os.path.getsize(a) if exists else None,
                "created_at": created,
                "available": exists,
            })
    text = _run_text(run, meta)
    if text:
        items.append({
            "id": f"sum:{run['id']}",
            "task_id": task["id"], "run_id": run["id"],
            "title": "Run summary",
            "kind": "text",
            "content_type": "text/plain",
            "size": len(text.encode("utf-8", "replace")),
            "created_at": created,
            "available": True,
        })
    return items

def _attachment_items(con, task):
    """Store attachments (source #4). The table is schema-only today
    (0 rows, no producer); the contract includes it so a future
    producer lights up with no contract change — and an empty table
    yields an honest empty list, never fabricated items."""
    try:
        rows = [dict(r) for r in con.execute(
            "SELECT * FROM task_attachments WHERE task_id = ?", (task["id"],))]
    except sqlite3.Error:
        return []
    items = []
    for r in rows:
        p = r.get("stored_path") or ""
        items.append({
            "id": f"att:{r['id']}",
            "task_id": task["id"], "run_id": None,
            "title": r.get("filename") or os.path.basename(p),
            "kind": "attachment",
            "content_type": r.get("content_type") or _infer_type(p),
            "size": r.get("size"),
            "created_at": r.get("created_at"),
            "available": bool(p) and os.path.isfile(p),
        })
    return items

def _log_item(task):
    p = os.path.join(LOG_ROOT, task["id"] + ".log")
    if not os.path.isfile(p):
        return None
    return {
        "id": f"log:{task['id']}",
        "task_id": task["id"], "run_id": None,
        "title": "Run log",
        "kind": "log",
        "content_type": "text/plain",
        "size": os.path.getsize(p),
        "created_at": task.get("completed_at") or task.get("created_at"),
        "available": True,
    }

def _sort_outputs(items):
    items.sort(key=lambda it: (_ts(it.get("created_at")), it["id"]), reverse=True)
    return items

def task_outputs(task_id):
    """All output items belonging to one task, newest first — run
    artifacts + run text + attachments + the per-task run log.
    None when the task does not exist (the route answers 404)."""
    con = _con()
    row = con.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()
    if row is None:
        con.close()
        return None
    task = dict(row)
    items = []
    for r in con.execute(
            "SELECT * FROM task_runs WHERE task_id = ? ORDER BY started_at DESC",
            (task_id,)):
        items.extend(_run_output_items(task, dict(r)))
    items.extend(_attachment_items(con, task))
    con.close()
    li = _log_item(task)
    if li:
        items.append(li)
    return _sort_outputs(items)

def board_outputs(limit, before):
    """Board-level output list (design SS2): aggregates run artifacts
    and run text across tasks (plus attachments when the table has
    rows). Run logs are per-task only — they belong to the Request
    Detail surface, not the board feed. Cursor is the last item's
    '<created_at>:<id>'; next_before mirrors the events routes."""
    limit = max(1, min(limit, 500))
    con = _con()
    tasks = {r["id"]: dict(r) for r in con.execute("SELECT * FROM tasks")}
    items = []
    for r in con.execute("SELECT * FROM task_runs"):
        run = dict(r)
        task = tasks.get(run.get("task_id"))
        if task is not None:
            items.extend(_run_output_items(task, run))
    for task in tasks.values():
        items.extend(_attachment_items(con, task))
    con.close()
    _sort_outputs(items)
    if before:
        cur = _output_cursor_key(before)
        if cur is not None:
            items = [it for it in items
                     if (_ts(it.get("created_at")), it["id"]) < cur]
    page = items[:limit]
    next_before = None
    if len(page) == limit and page:
        last = page[-1]
        next_before = f"{last.get('created_at')}:{last['id']}"
    return {"outputs": page, "next_before": next_before}

def _output_cursor_key(before):
    try:
        ts_part, id_part = before.split(":", 1)
        return (float(ts_part), id_part)
    except (ValueError, AttributeError):
        return None

def _confined(path, roots):
    cp = os.path.normcase(os.path.realpath(path))
    for r in roots:
        cr = os.path.normcase(os.path.realpath(r))
        if cp == cr or cp.startswith(cr + os.sep):
            return True
    return False

def _denied(path):
    cp = os.path.realpath(path)
    segs = [s.lower() for s in re.split(r"[\\/]+", cp) if s]
    if not segs:
        return True
    name = segs[-1]
    if name in DENY_NAMES or name.startswith(".env"):
        return True
    if name.endswith(DENY_SUFFIXES) or "credential" in name:
        return True
    return any(s in DENY_SEGMENTS for s in segs[:-1])

def _bounded_text(data):
    """(content, preview, truncated, preview_truncated) for a bytes
    payload under the design's caps: content 1 MB, preview 64 KB,
    both cut with the truncation flags set (rule 4)."""
    truncated = len(data) > CONTENT_CAP
    body = data[:CONTENT_CAP]
    preview_truncated = len(body) > PREVIEW_CAP
    preview = body[:PREVIEW_CAP]
    return (body.decode("utf-8", "replace"),
            preview.decode("utf-8", "replace"),
            truncated, preview_truncated)

def _serve_file(item, path, roots, tail=False):
    """Content-route file leg, in the design's check order: honest
    absence (410) -> confinement (403) -> never-served set (403) ->
    bounded text, or metadata only for binaries (v1)."""
    if not os.path.isfile(path):
        return 410, {"ok": False, "error": "output file no longer exists",
                     "output": item}
    if not _confined(path, roots):
        return 403, {"ok": False,
                     "error": "output resolves outside the allowed roots",
                     "output": item}
    if _denied(path):
        return 403, {"ok": False,
                     "error": "output is in the never-served set",
                     "output": item}
    if not _is_textual(item.get("content_type"), path):
        return 200, {"ok": True, "output": item, "content": None,
                     "preview": None, "truncated": False,
                     "preview_truncated": False, "metadata_only": True}
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        if tail and size > CONTENT_CAP:
            f.seek(size - CONTENT_CAP)
            data = f.read()
            truncated = True
            content = data.decode("utf-8", "replace")
            preview_truncated = len(data) > PREVIEW_CAP
            preview = data[:PREVIEW_CAP].decode("utf-8", "replace")
            return 200, {"ok": True, "output": item, "content": content,
                         "preview": preview, "truncated": truncated,
                         "preview_truncated": preview_truncated,
                         "metadata_only": False, "tail": True}
        data = f.read(CONTENT_CAP + 1)
    content, preview, truncated, preview_truncated = _bounded_text(data)
    return 200, {"ok": True, "output": item, "content": content,
                 "preview": preview, "truncated": truncated,
                 "preview_truncated": preview_truncated,
                 "metadata_only": False}

def output_content(task_id, output_id):
    """Resolve one output id for one task and serve its content.
    Returns (http_status, payload). The id resolves only against
    records belonging to this task — an id minted by another task is
    a 404 here, and no part of the id is ever treated as a path."""
    con = _con()
    row = con.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()
    if row is None:
        con.close()
        return 404, {"ok": False, "error": "task not found"}
    task = dict(row)
    kind, _, rest = (output_id or "").partition(":")
    if kind == "art":
        run_id, _, idx = rest.rpartition(":")
        run_row = con.execute(
            "SELECT * FROM task_runs WHERE task_id = ? AND id = ?",
            (task_id, run_id)).fetchone()
        if run_row is None:
            con.close()
            return 404, {"ok": False, "error": "output not found"}
        run = dict(run_row)
        meta = _parse_meta(run.get("metadata"))
        arts = meta.get("artifacts")
        try:
            i = int(idx)
        except ValueError:
            i = -1
        if not isinstance(arts, list) or not (0 <= i < len(arts)) \
                or not isinstance(arts[i], str):
            con.close()
            return 404, {"ok": False, "error": "output not found"}
        items = [it for it in _run_output_items(task, run)
                 if it["id"] == output_id]
        con.close()
        if not items:
            return 404, {"ok": False, "error": "output not found"}
        roots = [r for r in (task.get("workspace_path"),) if r] + \
            list(CONTENT_ROOTS)
        return _serve_file(items[0], arts[i], roots)
    if kind == "sum":
        run_row = con.execute(
            "SELECT * FROM task_runs WHERE task_id = ? AND id = ?",
            (task_id, rest)).fetchone()
        con.close()
        if run_row is None:
            return 404, {"ok": False, "error": "output not found"}
        run = dict(run_row)
        text = _run_text(run, _parse_meta(run.get("metadata")))
        items = [it for it in _run_output_items(task, run)
                 if it["id"] == output_id]
        if not text or not items:
            return 404, {"ok": False, "error": "output not found"}
        content, preview, truncated, preview_truncated = \
            _bounded_text(text.encode("utf-8", "replace"))
        return 200, {"ok": True, "output": items[0], "content": content,
                     "preview": preview, "truncated": truncated,
                     "preview_truncated": preview_truncated,
                     "metadata_only": False}
    if kind == "log":
        if rest != task_id:
            con.close()
            return 404, {"ok": False, "error": "output not found"}
        con.close()
        item = _log_item(task)
        if item is None:
            return 410, {"ok": False,
                         "error": "output file no longer exists",
                         "output": {"id": output_id, "task_id": task_id,
                                    "kind": "log", "available": False}}
        return _serve_file(item, os.path.join(LOG_ROOT, task_id + ".log"),
                           [LOG_ROOT], tail=True)
    if kind == "att":
        try:
            att_row = con.execute(
                "SELECT * FROM task_attachments WHERE task_id = ? AND id = ?",
                (task_id, rest)).fetchone()
        except sqlite3.Error:
            att_row = None
        if att_row is None:
            con.close()
            return 404, {"ok": False, "error": "output not found"}
        items = _attachment_items(con, task)
        con.close()
        item = next((it for it in items if it["id"] == output_id), None)
        if item is None:
            return 404, {"ok": False, "error": "output not found"}
        return _serve_file(item, dict(att_row).get("stored_path") or "",
                           [ATTACH_ROOT])
    con.close()
    return 404, {"ok": False, "error": "output not found"}

# ---------------------------------------------------------------- S3-05
# Web Push (deliverable 18 SS4.5 follow-on; decision D-06, approved by
# the project owner Dec 9, 2026). The bridge's one store of its own:
# push subscriptions in a bridge-owned SQLite file next to the kanban
# store. The kanban store stays read-only — nothing in this section
# writes to it. The VAPID public key is served here so the app
# fetches it instead of hardcoding it; the private key never enters
# this process — it lives on-host with the push sender
# (push_sender.py), the only component that signs.

PUSH_DB = os.environ.get("BRIDGE_PUSH_DB", "").strip() or \
    os.path.join(os.path.dirname(DB), "bridge-push.db")
VAPID_PUBLIC_KEY = os.environ.get("BRIDGE_VAPID_PUBLIC_KEY", "").strip()
_push_lock = threading.Lock()

def _push_con():
    con = sqlite3.connect(PUSH_DB, timeout=10)
    con.row_factory = sqlite3.Row
    con.execute(
        "CREATE TABLE IF NOT EXISTS push_subscriptions ("
        " endpoint TEXT PRIMARY KEY, p256dh TEXT NOT NULL,"
        " auth TEXT NOT NULL, created_at INTEGER NOT NULL,"
        " updated_at INTEGER NOT NULL)")
    return con

def push_count():
    if not os.path.exists(PUSH_DB):
        return 0
    with _push_lock:
        con = _push_con()
        try:
            return con.execute(
                "SELECT COUNT(*) FROM push_subscriptions").fetchone()[0]
        finally:
            con.close()

def push_subscriptions():
    """All stored subscriptions (the push sender's input)."""
    if not os.path.exists(PUSH_DB):
        return []
    with _push_lock:
        con = _push_con()
        try:
            return [dict(r) for r in con.execute(
                "SELECT endpoint, p256dh, auth FROM push_subscriptions"
                " ORDER BY created_at")]
        finally:
            con.close()

def push_subscribe(endpoint, p256dh, auth):
    """Insert or refresh one subscription (a browser re-subscribing
    the same endpoint updates its keys). Returns (created, count)."""
    now = int(time.time())
    with _push_lock:
        con = _push_con()
        try:
            existed = con.execute(
                "SELECT 1 FROM push_subscriptions WHERE endpoint = ?",
                (endpoint,)).fetchone() is not None
            con.execute(
                "INSERT INTO push_subscriptions"
                " (endpoint, p256dh, auth, created_at, updated_at)"
                " VALUES (?, ?, ?, ?, ?)"
                " ON CONFLICT(endpoint) DO UPDATE SET"
                " p256dh = excluded.p256dh, auth = excluded.auth,"
                " updated_at = excluded.updated_at",
                (endpoint, p256dh, auth, now, now))
            con.commit()
            n = con.execute(
                "SELECT COUNT(*) FROM push_subscriptions").fetchone()[0]
            return (not existed), n
        finally:
            con.close()

def push_remove(endpoint):
    """Delete one subscription — unsubscribe, or the sender pruning
    a dead endpoint. Returns (removed, count)."""
    if not os.path.exists(PUSH_DB):
        return False, 0
    with _push_lock:
        con = _push_con()
        try:
            cur = con.execute(
                "DELETE FROM push_subscriptions WHERE endpoint = ?",
                (endpoint,))
            con.commit()
            n = con.execute(
                "SELECT COUNT(*) FROM push_subscriptions").fetchone()[0]
            return cur.rowcount > 0, n
        finally:
            con.close()

_NATIVE_PUSH_PREFERENCES = frozenset({
    "finished", "stuck", "needs_approval", "failed",
    "time_sensitive_approval",
})
_NATIVE_PUSH_REGISTER_FIELDS = frozenset({
    "device_token", "platform", "topic", "preferences", "show_task_names",
})
_NATIVE_PUSH_REMOVE_FIELDS = frozenset({"device_token", "platform", "topic"})

def _native_push_con():
    """Open the bridge-owned push store; never the read-only kanban store."""
    con = sqlite3.connect(PUSH_DB, timeout=10)
    con.row_factory = sqlite3.Row
    _native_push_store.ensure_registration_table(con)
    return con

def _validate_native_push_identity(body, expected_fields):
    if not isinstance(body, dict) or set(body) != expected_fields:
        return None, "request fields are invalid"
    device_token = body.get("device_token")
    if not isinstance(device_token, str) or re.fullmatch(
            r"(?:[0-9a-fA-F]{2}){1,256}", device_token) is None:
        return None, "device_token must be bounded hexadecimal text"
    platform = body.get("platform")
    if not isinstance(platform, str) or platform not in ("ios", "visionos"):
        return None, "platform must be ios or visionos"
    topic = body.get("topic")
    if not isinstance(topic, str) or len(topic) > 255 or re.fullmatch(
            r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", topic) is None:
        return None, "topic must be a valid bounded bundle identifier"
    return {
        "device_token": device_token.lower(),
        "platform": platform,
        "topic": topic,
    }, None

def validate_native_push_registration(body):
    identity, error = _validate_native_push_identity(
        body, _NATIVE_PUSH_REGISTER_FIELDS)
    if error:
        return None, error
    preferences = body.get("preferences")
    if not isinstance(preferences, dict) or set(preferences) != _NATIVE_PUSH_PREFERENCES:
        return None, "preferences must contain all notification choices"
    if any(type(value) is not bool for value in preferences.values()):
        return None, "preference values must be booleans"
    show_task_names = body.get("show_task_names")
    if type(show_task_names) is not bool:
        return None, "show_task_names must be a boolean"
    return {
        **identity,
        "preferences": preferences,
        "show_task_names": show_task_names,
    }, None

def validate_native_push_removal(body):
    return _validate_native_push_identity(body, _NATIVE_PUSH_REMOVE_FIELDS)

def native_push_subscribe(subscription, device_id=None):
    """Insert or update one native device preference record.

    ``device_id`` is the paired device that asked, or None for the shared
    token. The latest registration of a phone decides which one it is."""
    now = int(time.time())
    preferences_json = json.dumps(
        subscription["preferences"], sort_keys=True, separators=(",", ":"))
    with _push_lock:
        con = _native_push_con()
        try:
            con.execute(
                "INSERT INTO native_push_subscriptions"
                " (device_token, platform, topic, preferences_json,"
                " show_task_names, created_at, updated_at, device_id)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                " ON CONFLICT(device_token, platform, topic) DO UPDATE SET"
                " preferences_json = excluded.preferences_json,"
                " show_task_names = excluded.show_task_names,"
                " updated_at = excluded.updated_at,"
                " device_id = excluded.device_id",
                (subscription["device_token"], subscription["platform"],
                 subscription["topic"], preferences_json,
                 int(subscription["show_task_names"]), now, now, device_id))
            con.commit()
        finally:
            con.close()

def native_push_remove(identity):
    """Remove one native device record; absence is an idempotent success."""
    with _push_lock:
        con = _native_push_con()
        try:
            con.execute(
                "DELETE FROM native_push_subscriptions"
                " WHERE device_token = ? AND platform = ? AND topic = ?",
                (identity["device_token"], identity["platform"],
                 identity["topic"]))
            con.commit()
        finally:
            con.close()

# True once this process has started sending to Apple; set at startup.
NATIVE_PUSH_SENDING = False

DISPATCH_IDEMPOTENCY_WINDOW_SECONDS = 10 * 60
_dispatch_idempotency_lock = threading.Lock()

def _dispatch_state_con():
    """Open bridge-owned state; dispatch replay records never touch the board."""
    con = sqlite3.connect(PUSH_DB, timeout=10)
    con.row_factory = sqlite3.Row
    con.execute(
        "CREATE TABLE IF NOT EXISTS dispatch_idempotency ("
        " key_hash TEXT PRIMARY KEY,"
        " expires_at INTEGER NOT NULL,"
        " response_status INTEGER,"
        " response_json TEXT)")
    return con

def dispatch_idempotency_key(headers):
    values = headers.get_all("Idempotency-Key", [])
    if not values:
        return None, None
    if len(values) != 1:
        return None, "Idempotency-Key must appear once"
    value = values[0].strip()
    if re.fullmatch(r"[A-Za-z0-9._~-]{1,128}", value) is None:
        return None, "Idempotency-Key is malformed"
    return value, None

def run_idempotent_dispatch(key):
    """Run once per key during the replay window; return status and response."""
    key_hash = hashlib.sha256(key.encode("ascii")).hexdigest()
    now = int(time.time())
    with _dispatch_idempotency_lock:
        con = _dispatch_state_con()
        try:
            con.execute("BEGIN IMMEDIATE")
            con.execute(
                "DELETE FROM dispatch_idempotency WHERE expires_at <= ?",
                (now,))
            row = con.execute(
                "SELECT expires_at, response_status, response_json"
                " FROM dispatch_idempotency WHERE key_hash = ?",
                (key_hash,)).fetchone()
            if row is not None:
                con.commit()
                if row["response_json"] is None:
                    return 409, {
                        "ok": False,
                    "error": ("a dispatch with this key has started; "
                              "its result is not available"),
                        "idempotent_replay": True,
                    }
                response = json.loads(row["response_json"])
                response["idempotent_replay"] = True
                return row["response_status"], response
            con.execute(
                "INSERT INTO dispatch_idempotency"
                " (key_hash, expires_at, response_status, response_json)"
                " VALUES (?, ?, NULL, NULL)",
                (key_hash, now + DISPATCH_IDEMPOTENCY_WINDOW_SECONDS))
            con.commit()
        finally:
            con.close()

    response_status, response = run_dispatch()
    response["idempotent_replay"] = False

    with _dispatch_idempotency_lock:
        con = _dispatch_state_con()
        try:
            con.execute(
                "UPDATE dispatch_idempotency SET response_status = ?,"
                " response_json = ? WHERE key_hash = ?",
                (response_status, json.dumps(response, separators=(",", ":")),
                 key_hash))
            con.commit()
        finally:
            con.close()
    return response_status, response

def _b64url_bytes(value):
    """Decoded bytes of a base64url string, or None when malformed."""
    if not isinstance(value, str) or not value or len(value) > 512:
        return None
    if re.fullmatch(r"[A-Za-z0-9_-]+={0,2}", value) is None:
        return None
    try:
        return base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    except (binascii.Error, ValueError):
        return None

def validate_subscription(body):
    """Validate a Web Push subscription in the shape
    PushSubscription.toJSON() produces — {endpoint, keys: {p256dh,
    auth}} — optionally wrapped in a 'subscription' member.
    Returns (endpoint, p256dh, auth, error); error is None on
    success. p256dh must be the 65-byte uncompressed EC point and
    auth at least 16 bytes, per RFC 8291."""
    if not isinstance(body, dict):
        return None, None, None, "invalid JSON body"
    sub = body.get("subscription")
    if not isinstance(sub, dict):
        sub = body
    endpoint = sub.get("endpoint")
    keys = sub.get("keys")
    if not isinstance(keys, dict):
        keys = {}
    if not isinstance(endpoint, str) \
            or not endpoint.startswith("https://") \
            or len(endpoint) > 2048 \
            or any(ch.isspace() for ch in endpoint):
        return None, None, None, \
            "subscription endpoint must be an https URL"
    p256dh_raw = _b64url_bytes(keys.get("p256dh"))
    if p256dh_raw is None or len(p256dh_raw) != 65 \
            or p256dh_raw[0] != 0x04:
        return None, None, None, \
            "subscription keys.p256dh must be a base64url" \
            " uncompressed EC point"
    auth_raw = _b64url_bytes(keys.get("auth"))
    if auth_raw is None or len(auth_raw) < 16:
        return None, None, None, \
            "subscription keys.auth must be base64url," \
            " at least 16 bytes"
    return endpoint, keys["p256dh"], keys["auth"], None

def hermes_command():
    """Resolve the Hermes CLI to one absolute path: (path, None), or
    (None, reason) when it cannot be run safely.

    The bridge never hands a command line to a shell. It finds the
    executable once per call (`BRIDGE_HERMES_BIN` if set, otherwise the
    first `hermes` on PATH) and starts that file directly with an argument
    list. On Windows a batch file is refused: Windows runs `.cmd` and
    `.bat` files through the command interpreter even without a shell, and
    that interpreter would re-read task titles and comment text as command
    syntax."""
    configured = os.environ.get("BRIDGE_HERMES_BIN", "").strip()
    found = configured or shutil.which("hermes")
    if not found:
        return None, "the hermes command was not found on this host"
    path = os.path.abspath(found)
    if not os.path.isfile(path):
        return None, "the configured hermes command is not a file"
    if os.name == "nt" and path.lower().endswith((".cmd", ".bat")):
        return None, ("the hermes command is a batch file, which cannot be"
                      " run safely; set BRIDGE_HERMES_BIN to the executable")
    return path, None

def run_kanban(args, timeout=90):
    """Run a supported `hermes kanban` CLI verb (argv form, never a shell
    string, so task titles and comment text cannot become shell syntax).
    `args` starts with "hermes", which is replaced by the resolved
    executable. Returns (ok, output tail) in the same shape as the
    dispatch route."""
    path, problem = hermes_command()
    if path is None:
        return False, problem
    try:
        r = subprocess.run([path, *args[1:]], capture_output=True, text=True,
                           timeout=timeout)
        return r.returncode == 0, (r.stdout or r.stderr or "")[-400:]
    except Exception as e:
        return False, str(e)

def run_dispatch():
    """Run `hermes kanban dispatch` (90 s timeout) without a shell.
    Returns (status, response) in the dispatch route's existing shape:
    200 with the command's result, or 500 when it could not be run."""
    path, problem = hermes_command()
    if path is None:
        return 500, {"ok": False, "error": problem}
    try:
        r = subprocess.run([path, "kanban", "dispatch"], capture_output=True,
                           text=True, timeout=90)
        return 200, {"ok": r.returncode == 0,
                     "output": (r.stdout or r.stderr or "")[-400:]}
    except Exception as e:
        return 500, {"ok": False, "error": str(e)}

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
                  MAX(COALESCE(ended_at, last_heartbeat_at, started_at)) AS last_active,
                  SUM(CASE WHEN status = 'running' THEN 1 ELSE 0 END) AS running_count
           FROM task_runs GROUP BY profile ORDER BY profile""")]
    latest_rows = [dict(r) for r in con.execute(
        """WITH profile_latest AS (
               SELECT profile,
                      MAX(COALESCE(ended_at, last_heartbeat_at, started_at)) AS last_touch
               FROM task_runs GROUP BY profile
           ),
           latest_run_ids AS (
               SELECT MAX(r.id) AS run_id
               FROM task_runs r
               JOIN profile_latest p
                 ON r.profile IS p.profile
                AND COALESCE(r.ended_at, r.last_heartbeat_at, r.started_at) IS p.last_touch
               GROUP BY r.profile
           )
           SELECT r.profile, r.task_id, t.status AS task_status
           FROM latest_run_ids latest
           JOIN task_runs r ON r.id = latest.run_id
           LEFT JOIN tasks t ON t.id = r.task_id
           ORDER BY r.profile""")]
    con.close()
    latest_by_profile = {}
    for row in latest_rows:
        latest_by_profile.setdefault(row["profile"], row)
    for row in rows:
        running_count = row.pop("running_count")
        latest = latest_by_profile.get(row["profile"])
        task_id = latest.get("task_id") if latest else None
        row["recent_task"] = (
            {"id": task_id, "status": latest.get("task_status")}
            if task_id is not None else None)
        if running_count:
            row["state"] = "working"
        elif latest and latest.get("task_status") == "blocked":
            row["state"] = "blocked"
        else:
            row["state"] = "idle"
            row["idle_since"] = row["last_active"]
    return rows

# ---------------------------------------------------------------- Argon 0
# Ordered, resumable event spine. Discovery verdict (live store study,
# Dec 10, 2026): the kanban store already carries a native audit table,
# task_events, whose id is INTEGER PRIMARY KEY AUTOINCREMENT -- durable,
# monotonic, and never reused within the life of that database. The spine
# therefore uses that id directly as `seq`; no bridge-minted sequence and
# no bridge state file exist to drift from the store, and a bridge restart
# resumes from the store itself. What the store does NOT provide is a
# change notification, so one bridge thread polls the read-only store for
# id > head (polling-derived delivery over a native log -- delivery
# latency is bounded by the poll interval, ordering is not).
#
# Honest scope: only mutations the store records in task_events are
# streamed. There is no agents table (agent state is derived from tasks
# and runs), no task updated_at, comments are not one-to-one with
# `commented` events, and document/output files on disk can change with
# no store record at all. A snapshot is the reconciliation path for
# everything outside the event log; see the bridge README.
#
# Each streamed event carries the owning task's board row as observed
# when the bridge first saw the event (null when the row is gone), so a
# client that starts from a snapshot and applies events in seq order
# converges on the board. That row is observation-time state, not a
# historical record of the task at the event's own timestamp: several
# events first seen in one poll carry the same, latest row. Applying an
# event is an idempotent upsert (or removal when task is null), so
# replaying an already-applied seq changes nothing.
import hashlib as _hashlib
import hmac as _hmac
from collections import deque as _deque

def _token_matches(got):
    """Require a configured token and compare its bytes without timing leaks."""
    if not TOKEN or not isinstance(got, str):
        return False
    try:
        return _hmac.compare_digest(got.encode("utf-8"), TOKEN.encode("utf-8"))
    except UnicodeEncodeError:
        return False


# -- Device-credential authorization (A2) --------------------------------
# Every route is classified explicitly; anything not listed fails closed
# for device credentials so new or unknown routes never leak handler work.
ROUTE_PUBLIC = "public"
ROUTE_READ = "read"
ROUTE_CONTROLS = "controls"
ROUTE_LEGACY_ONLY = "legacy_only"
ROUTE_UNKNOWN = "unknown"

_EXACT_ROUTE_CLASSES = {
    ("GET", "/api/health"): ROUTE_PUBLIC,
    ("POST", "/api/pairing/claim"): ROUTE_PUBLIC,
    ("POST", "/api/pairing/collect"): ROUTE_PUBLIC,
    ("GET", "/api/spine/snapshot"): ROUTE_READ,
    ("GET", "/api/spine/events"): ROUTE_READ,
    ("GET", "/api/spine/stream"): ROUTE_READ,
    ("GET", "/api/pressure"): ROUTE_READ,
    ("GET", "/api/addons"): ROUTE_READ,
    ("GET", "/api/board"): ROUTE_READ,
    ("GET", "/api/agents"): ROUTE_READ,
    ("GET", "/api/events"): ROUTE_READ,
    ("GET", "/api/outputs"): ROUTE_READ,
    ("GET", "/api/push/key"): ROUTE_LEGACY_ONLY,
    ("GET", "/api/push/status"): ROUTE_LEGACY_ONLY,
    ("POST", "/api/dispatch"): ROUTE_CONTROLS,
    ("POST", "/api/tasks"): ROUTE_CONTROLS,
    ("POST", "/api/push/subscribe"): ROUTE_LEGACY_ONLY,
    ("POST", "/api/push/unsubscribe"): ROUTE_LEGACY_ONLY,
    # A phone's own notification choices change nothing on the board, so
    # access to read the board is enough to set them.
    ("PUT", "/api/push/subscription"): ROUTE_READ,
    ("DELETE", "/api/push/subscription"): ROUTE_READ,
}
_TASK_READ_PATTERNS = (
    re.compile(r"\A/api/task/[^/]+\Z"),
    re.compile(r"\A/api/task/[^/]+/(?:runs|events|comments|outputs)\Z"),
    re.compile(r"\A/api/task/[^/]+/outputs/[^/]+\Z"),
    re.compile(r"\A/api/task/[^/]+/outputs/[^/]+/provenance\Z"),
)
_TASK_CONTROLS_RE = re.compile(
    r"\A/api/tasks/[^/]+/(?:" + "|".join(TASK_VERBS) + r")\Z")
_DEVICE_QUERY_PARAMS = frozenset(("token", "credential", "device_credential"))


def classify_route(method, path):
    """Classify ``(method, path)`` for device authorization (default deny)."""
    if method == "OPTIONS":
        return ROUTE_PUBLIC
    exact = _EXACT_ROUTE_CLASSES.get((method, path))
    if exact is not None:
        return exact
    if method == "GET" and path.startswith("/api/task/"):
        for pattern in _TASK_READ_PATTERNS:
            if pattern.match(path):
                return ROUTE_READ
        return ROUTE_UNKNOWN
    if method == "POST" and _TASK_CONTROLS_RE.match(path):
        return ROUTE_CONTROLS
    return ROUTE_UNKNOWN


LAST_SEEN_TIMEOUT_SECONDS = 0.25
MAX_PAIRING_BODY_BYTES = 2048
PAIRING_BODY_READ_TIMEOUT_SECONDS = 2.0
_PAIRING_CLAIM_KEYS = frozenset(("pairing_id", "code", "device_label"))
_PAIRING_COLLECT_KEYS = frozenset(("pairing_id", "claim_secret"))
PAIRING_RATE_MAX_SOURCES = 256


class _PairingRateLimiter:
    """Bounded in-memory sliding-window rate limiter for pairing routes.

    Tracks only monotonic timestamps per source address and globally —
    never codes, claim secrets, credentials, or pairing ids.
    """

    def __init__(self, window_seconds, per_source, global_limit,
                 max_sources=PAIRING_RATE_MAX_SOURCES, clock=None):
        self._window = float(window_seconds)
        self._per_source = int(per_source)
        self._global_limit = int(global_limit)
        self._max_sources = int(max_sources)
        self._clock = clock or time.monotonic
        self._lock = threading.Lock()
        self._global = _deque()
        self._by_source = {}

    def _prune(self, dq, cutoff):
        while dq and dq[0] <= cutoff:
            dq.popleft()

    def allow(self, source):
        """Return (allowed, retry_after_seconds)."""
        with self._lock:
            # Sample time under the same lock as pruning/appending so
            # concurrent callers cannot insert out-of-order timestamps.
            now = float(self._clock())
            cutoff = now - self._window
            self._prune(self._global, cutoff)
            if len(self._global) >= self._global_limit:
                retry = max(1, int(self._window - (now - self._global[0])) + 1)
                return False, retry
            bucket = self._by_source.get(source)
            if bucket is not None:
                self._prune(bucket, cutoff)
                if not bucket:
                    del self._by_source[source]
                    bucket = None
            if bucket is not None and len(bucket) >= self._per_source:
                retry = max(1, int(self._window - (now - bucket[0])) + 1)
                return False, retry
            if bucket is None:
                if len(self._by_source) >= self._max_sources:
                    stale = [k for k, dq in self._by_source.items()
                             if not dq or dq[-1] <= cutoff]
                    for k in stale:
                        del self._by_source[k]
                if len(self._by_source) >= self._max_sources:
                    # Never evict a live bucket: doing so resets that
                    # source's per-source quota. Reject until a bucket
                    # naturally expires instead.
                    return False, max(
                        1, int(self._window - (now - min(
                            dq[-1] for dq in self._by_source.values()))) + 1)
                bucket = _deque()
                self._by_source[source] = bucket
            bucket.append(now)
            self._global.append(now)
            return True, 0


def _no_duplicate_json_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError("duplicate key")
        out[key] = value
    return out


def _lookup_device_credential(presented):
    """Look up a device credential without ever creating a pairing store.

    Any missing pairing module or unset, absent, unreadable, or corrupt
    store fails closed as ("unknown", None). Credentials are never logged
    or echoed.
    """
    if _pairing is None or not PAIRING_DB:
        return None, "unknown", None
    try:
        store = _pairing.PairingStore.open_existing(PAIRING_DB)
        status, record = store.lookup_credential(presented)
    except (ValueError, sqlite3.Error, OSError):
        return None, "unknown", None
    return store, status, record


def _device_is_active(device_id):
    """Recheck whether a device id is still active without retaining secrets."""
    if _pairing is None or not PAIRING_DB or not device_id:
        return False
    try:
        store = _pairing.PairingStore.open_existing(PAIRING_DB)
        return store.device_status(device_id) == _pairing.DEVICE_ACTIVE
    except (ValueError, sqlite3.Error, OSError):
        return False


def _device_keeps_notifications(device_id):
    """Whether a paired device may still be told about work.

    Unlike ``_device_is_active`` this lets a store error through: the caller
    deletes what is no longer allowed, and must not do that over a busy or
    unreadable file."""
    if _pairing is None or not PAIRING_DB:
        return False
    store = _pairing.PairingStore.open_existing(PAIRING_DB)
    return store.device_status(device_id) == _pairing.DEVICE_ACTIVE


def _touch_device_best_effort(store, device_id):
    """Update last-seen for an active device with a bounded lock timeout."""
    if store is None:
        return
    try:
        store.touch_device(device_id, timeout=LAST_SEEN_TIMEOUT_SECONDS)
    except (ValueError, sqlite3.Error, OSError):
        print("PAIRING last_seen update failed", flush=True)

def _spine_env_int(name, default, lo, hi):
    try:
        return max(lo, min(hi, int(os.environ.get(name, "").strip() or default)))
    except ValueError:
        return default

def _spine_env_float(name, default, lo, hi):
    try:
        return max(lo, min(hi, float(os.environ.get(name, "").strip() or default)))
    except ValueError:
        return default

SPINE_BUFFER = _spine_env_int("BRIDGE_SPINE_BUFFER", 5000, 10, 50000)
SPINE_POLL_SECONDS = _spine_env_float("BRIDGE_SPINE_POLL_SECONDS", 0.5, 0.05, 30.0)
SPINE_HEARTBEAT_SECONDS = _spine_env_float(
    "BRIDGE_SPINE_HEARTBEAT_SECONDS", 15.0, 0.1, 120.0)
SPINE_MAX_STREAMS = _spine_env_int("BRIDGE_SPINE_MAX_STREAMS", 16, 1, 128)
DEVICE_STREAM_RECHECK_SECONDS = _spine_env_float(
    "BRIDGE_DEVICE_STREAM_RECHECK_SECONDS", 2.0, 0.05, 30.0)
PAIRING_RATE_WINDOW_SECONDS = _spine_env_float(
    "BRIDGE_PAIRING_RATE_WINDOW_SECONDS", 60.0, 0.1, 3600.0)
PAIRING_RATE_PER_SOURCE = _spine_env_int(
    "BRIDGE_PAIRING_RATE_PER_SOURCE", 20, 1, 1000)
PAIRING_RATE_GLOBAL = _spine_env_int(
    "BRIDGE_PAIRING_RATE_GLOBAL", 60, 1, 5000)
PAIRING_LIMITER = _PairingRateLimiter(
    PAIRING_RATE_WINDOW_SECONDS, PAIRING_RATE_PER_SOURCE, PAIRING_RATE_GLOBAL)

_SPINE_SELECT = (
    "SELECT e.*, t.id AS _t_id, t.title AS _t_title,"
    " t.status AS _t_status, t.assignee AS _t_assignee,"
    " t.tenant AS _t_tenant, t.created_at AS _t_created_at"
    " FROM task_events e LEFT JOIN tasks t ON t.id = e.task_id")

def _spine_event(row, stream_id):
    r = dict(row)
    task = None
    if r.get("_t_id") is not None:
        task = {"id": r["_t_id"], "title": r["_t_title"],
                "status": r["_t_status"], "assignee": r["_t_assignee"],
                "tenant": r["_t_tenant"], "created_at": r["_t_created_at"]}
    try:
        payload = json.loads(r["payload"]) if r.get("payload") else None
    except (ValueError, TypeError):
        payload = r.get("payload")
    return {"seq": r["id"], "stream_id": stream_id, "kind": r["kind"],
            "task_id": r["task_id"], "run_id": r.get("run_id"),
            "created_at": r["created_at"], "payload": payload,
            "task": task}

class EventSpine:
    """Bounded in-memory ring over the store's native event log.

    Retention is the ring, deliberately: a cursor older than the ring
    gets an explicit snapshot_required instead of a silent partial
    replay, even though the store itself still holds the rows. That
    keeps one resume contract for live, restarted, and long-absent
    clients, and bounds bridge memory whatever the store grows to."""

    def __init__(self):
        self.cond = threading.Condition()
        self.ring = _deque(maxlen=SPINE_BUFFER)
        self.head = 0
        self.stream_id = None
        self.loaded = False
        self.last_error = None
        self._started = False
        self.stream_slots = threading.BoundedSemaphore(SPINE_MAX_STREAMS)

    def _stream_id(self, con):
        """Identity of this event log, derived from its first row, so it
        is stable across bridge restarts and changes if the database is
        ever replaced (when seq alone would silently mean something
        else). An empty log reports "empty"; the first event changes the
        id, which correctly forces early clients back to a snapshot."""
        row = con.execute(
            "SELECT id, task_id, created_at FROM task_events"
            " ORDER BY id LIMIT 1").fetchone()
        if row is None:
            return "empty"
        raw = f"task_events:{row[0]}:{row[1]}:{row[2]}".encode()
        return _hashlib.sha256(raw).hexdigest()[:16]

    def poll_once(self):
        """Load the ring on first use, then append every event past the
        head. Returns the number of new events; store errors are
        recorded, not raised, so a transient lock cannot kill the
        poller or a request."""
        with self.cond:
            try:
                con = _con()
                try:
                    sid = self._stream_id(con)
                    if not self.loaded or sid != self.stream_id:
                        # First load, or the database was replaced under
                        # us: start the ring again from the new log.
                        rows = con.execute(
                            _SPINE_SELECT + " ORDER BY e.id DESC LIMIT ?",
                            (SPINE_BUFFER,)).fetchall()
                        self.ring.clear()
                        self.ring.extend(
                            _spine_event(r, sid) for r in reversed(rows))
                        self.head = self.ring[-1]["seq"] if self.ring else 0
                        self.stream_id = sid
                        self.loaded = True
                        self.last_error = None
                        self.cond.notify_all()
                        return len(self.ring)
                    added = 0
                    while True:
                        rows = con.execute(
                            _SPINE_SELECT
                            + " WHERE e.id > ? ORDER BY e.id LIMIT 1000",
                            (self.head,)).fetchall()
                        if not rows:
                            break
                        for r in rows:
                            ev = _spine_event(r, sid)
                            self.ring.append(ev)
                            self.head = ev["seq"]
                        added += len(rows)
                        if len(rows) < 1000:
                            break
                    self.last_error = None
                    if added:
                        self.cond.notify_all()
                    return added
                finally:
                    con.close()
            except Exception as e:  # store briefly unavailable, etc.
                self.last_error = str(e)
                return 0

    def ensure_started(self):
        with self.cond:
            if self._started:
                return
            self._started = True
        self.poll_once()
        def loop():
            while True:
                time.sleep(SPINE_POLL_SECONDS)
                self.poll_once()
        threading.Thread(target=loop, daemon=True,
                         name="event-spine-poller").start()

    def bounds(self):
        with self.cond:
            return {"stream_id": self.stream_id,
                    "oldest_seq": self.ring[0]["seq"] if self.ring else None,
                    "head_seq": self.head, "buffer": SPINE_BUFFER}

    def cursor_problem(self, after, stream_id):
        """None when `after` can be resumed from the ring, else the
        snapshot_required payload. Conservative at the ring edge: a
        cursor that might have missed an evicted event is refused."""
        with self.cond:
            b = {"stream_id": self.stream_id,
                 "oldest_seq": self.ring[0]["seq"] if self.ring else None,
                 "head_seq": self.head, "buffer": SPINE_BUFFER}
            reason = None
            if stream_id and stream_id != self.stream_id:
                reason = "stream_id does not match this event log"
            elif after > self.head:
                reason = "cursor is ahead of the event log"
            elif self.ring and after < self.ring[0]["seq"] - 1:
                reason = "cursor is older than the retained event buffer"
            elif not self.ring and after != 0:
                reason = "cursor does not match an empty event log"
            if reason is None:
                return None
            return {"ok": False, "error": "snapshot_required",
                    "reason": reason, **b}

    def events_after(self, after, limit):
        with self.cond:
            out = [e for e in self.ring if e["seq"] > after][:limit]
            return out

    def snapshot(self):
        """Board + agents + seq read in ONE store transaction, so the
        seq names exactly the state returned: applying every event with
        a greater seq converges on the live board."""
        self.poll_once()
        con = _con()
        try:
            con.execute("BEGIN")
            seq = con.execute(
                "SELECT COALESCE(MAX(id), 0) FROM task_events").fetchone()[0]
            sid = self._stream_id(con)
            tasks = [dict(r) for r in con.execute(
                "SELECT id, title, status, assignee, tenant, created_at"
                " FROM tasks ORDER BY created_at")]
            agent_rows = [dict(r) for r in con.execute(
                """SELECT profile,
                          COUNT(*) AS runs,
                          SUM(CASE WHEN outcome = 'done' OR status = 'done' THEN 1 ELSE 0 END) AS done,
                          SUM(CASE WHEN outcome = 'failed' OR status = 'failed' THEN 1 ELSE 0 END) AS failed,
                          MAX(COALESCE(ended_at, last_heartbeat_at, started_at)) AS last_active
                   FROM task_runs GROUP BY profile ORDER BY profile""")]
            con.execute("COMMIT")
        finally:
            con.close()
        # Catch the ring up to at least the snapshot seq, so the client
        # can resume from it immediately.
        self.poll_once()
        counts = {}
        for t in tasks:
            counts[t["status"]] = counts.get(t["status"], 0) + 1
        return {"ok": True, "stream_id": sid, "seq": seq,
                **{k: v for k, v in self.bounds().items()
                   if k != "stream_id"},
                "board": {"tasks": tasks, "counts": counts,
                          "status_order": STATUS_ORDER},
                "agents": agent_rows}

SPINE = EventSpine()

# ---------------------------------------------------------------- Argon 1/2
# Derived pressure, output provenance, and the official add-on manifest.
# Read-only throughout, and deliberately narrow:
#
# * Pressure is counters, not a score. Every number is a count or a
#   duration over rows the kanban store actually recorded (tasks, runs,
#   events), returned with its basis so a client can label it derived.
#   There is no thermal/token/tool-error/turn telemetry here: the kanban
#   store has no such fields, and the bridge does not couple itself to
#   the agent's undocumented session store to go looking for them.
# * Time-in-state is reconstructed only from events whose resulting
#   status the store states or the documented lifecycle fixes. Intervals
#   the log cannot name (a creation event with no status, before the
#   first naming event) accumulate under "unknown", never a guess, and
#   each task reports whether the reconstruction still matches its row.
# * Provenance is record-level, never span-level: which runs recorded a
#   path, and the bytes as they are now. A file on disk can change with
#   no store record, so file provenance is "partial" at best; only text
#   held in the store itself is "verified". No filesystem path is served.
# * The add-on manifest lists only plugins the installer's own metadata
#   marks official-tier and that are still present on disk. Enabled /
#   configured state is not exposed by any source the bridge may read
#   (it does not parse the agent's config, which also holds secrets),
#   so it is reported as null, not assumed.
#
# Queued directives and a plan-only fork are NOT implemented here: no
# verified mechanism can bind or verify a running worker's compliance,
# and no verified mechanism hard-blocks a local worker's write tools.
# A stub that looked like either would be a fake control.

def _event_status(kind, payload):
    """(is_transition, status_or_None) for one event. Only kinds whose
    resulting status is stated in the payload or fixed by the documented
    lifecycle are transitions; a creation without a status is a
    transition to unknown (None), and everything else is not one."""
    p = payload if isinstance(payload, dict) else {}
    if kind == "created":
        s = p.get("status")
        return True, s if s in STATUS_ORDER else None
    if kind == "status":
        s = p.get("status")
        return True, s if s in STATUS_ORDER else None
    if kind in ("crashed", "rate_limited", "protocol_violation",
                "reclaimed"):
        s = p.get("retry_status")
        return True, s if s in STATUS_ORDER else None
    fixed = {"promoted": "ready", "dependency_wait": "todo",
             "claimed": "running", "blocked": "blocked",
             # The dispatcher auto-blocks after the failure limit
             # (documented); gave_up's retry_status names where an
             # unblock would send it, not where it sits.
             "gave_up": "blocked", "unblocked": "ready",
             "completed": "done", "archived": "archived"}
    if kind in fixed:
        return True, fixed[kind]
    return False, None

_PRESSURE_KINDS = ("claimed", "spawned", "crashed", "rate_limited",
                   "protocol_violation", "gave_up", "blocked",
                   "unblocked", "reclaimed", "worker_lost", "heartbeat",
                   "commented", "respawn_guarded")

def pressure(now=None):
    """Derived pressure counters per task and per agent profile, from
    one read transaction. No scalar score: weighting counters into
    "pressure" is a presentation choice, and baking one in here would
    present an opinion as telemetry."""
    now = int(time.time()) if now is None else int(now)
    con = _con()
    con.execute("BEGIN")
    tasks = [dict(r) for r in con.execute(
        "SELECT * FROM tasks ORDER BY created_at")]
    runs = [dict(r) for r in con.execute(
        "SELECT * FROM task_runs ORDER BY id")]
    events = [dict(r) for r in con.execute(
        "SELECT id, task_id, run_id, kind, payload, created_at"
        " FROM task_events ORDER BY id")]
    con.close()
    runs_by_task, run_by_id = {}, {}
    for r in runs:
        runs_by_task.setdefault(r["task_id"], []).append(r)
        run_by_id[r["id"]] = r
    events_by_task = {}
    for e in events:
        events_by_task.setdefault(e["task_id"], []).append(e)
    out_tasks = []
    for t in tasks:
        evs = events_by_task.get(t["id"], [])
        counts = {k: 0 for k in _PRESSURE_KINDS}
        durations, state, since = {}, None, None
        for e in evs:
            if e["kind"] in counts:
                counts[e["kind"]] += 1
            try:
                payload = json.loads(e["payload"]) if e.get("payload") else None
            except (ValueError, TypeError):
                payload = None
            is_transition, nxt = _event_status(e["kind"], payload)
            if not is_transition:
                continue
            at = int(_ts(e.get("created_at")))
            if since is not None and at > since:
                key = state or "unknown"
                durations[key] = durations.get(key, 0) + (at - since)
            if since is None or at >= since:
                state, since = nxt, at
        if since is not None and now > since:
            key = state or "unknown"
            durations[key] = durations.get(key, 0) + (now - since)
        truns = runs_by_task.get(t["id"], [])
        outcomes = {}
        for r in truns:
            o = r.get("outcome") or r.get("status") or "unknown"
            outcomes[o] = outcomes.get(o, 0) + 1
        active = next((r for r in reversed(truns)
                       if not _run_closed(r)), None)
        out_tasks.append({
            "task_id": t["id"], "status": t.get("status"),
            "assignee": t.get("assignee"), "tenant": t.get("tenant"),
            "created_at": t.get("created_at"),
            "time_in_state_seconds": durations,
            "current_state_since": since,
            "current_state_seconds": (max(0, now - since)
                                      if since is not None else None),
            "reconstructed_status": state,
            "reconstruction_matches": state == t.get("status"),
            "event_counts": counts,
            "runs": len(truns), "run_outcomes": outcomes,
            # Claims past the first are re-spawns the log recorded;
            # a blocked-absorption run row is not a retry.
            "respawns": max(0, counts["claimed"] - 1),
            "consecutive_failures": t.get("consecutive_failures"),
            "block_recurrences": t.get("block_recurrences"),
            "last_heartbeat_at": t.get("last_heartbeat_at"),
            "active_run": ({"run_id": active["id"],
                            "profile": active.get("profile"),
                            "started_at": active.get("started_at"),
                            "last_heartbeat_at":
                                active.get("last_heartbeat_at"),
                            "heartbeat_age_seconds": (
                                max(0, now - int(_ts(
                                    active.get("last_heartbeat_at"))))
                                if active.get("last_heartbeat_at")
                                else None)}
                           if active else None),
        })
    agents_map = {}
    for r in runs:
        a = agents_map.setdefault(r.get("profile"), {
            "profile": r.get("profile"), "runs": 0, "run_outcomes": {},
            "event_counts": {k: 0 for k in _PRESSURE_KINDS},
            "active_runs": 0, "assigned_open_tasks": 0})
        a["runs"] += 1
        o = r.get("outcome") or r.get("status") or "unknown"
        a["run_outcomes"][o] = a["run_outcomes"].get(o, 0) + 1
        if not _run_closed(r):
            a["active_runs"] += 1
    for e in events:
        r = run_by_id.get(e.get("run_id"))
        if r is not None and e["kind"] in _PRESSURE_KINDS:
            agents_map[r.get("profile")]["event_counts"][e["kind"]] += 1
    for t in tasks:
        if t.get("status") not in ("done", "archived") \
                and t.get("assignee") in agents_map:
            agents_map[t["assignee"]]["assigned_open_tasks"] += 1
    return {
        "derived": True, "as_of": now,
        "basis": {
            "source": "kanban store tasks/task_runs/task_events,"
                      " one read transaction",
            "time_in_state": "intervals between events whose resulting"
                             " status the payload states or the documented"
                             " lifecycle fixes; unnamed intervals are"
                             " 'unknown'; the open interval runs to as_of,"
                             " terminal states included",
            "respawns": "claimed events past the first",
            "absent": ["tool_errors", "turns", "tokens", "thermal"],
            "absent_reason": "no such fields in the kanban store; the"
                             " bridge does not read the agent's"
                             " undocumented session store",
            "score": None,
        },
        "tasks": out_tasks,
        "agents": sorted(agents_map.values(),
                         key=lambda a: a["profile"] or ""),
    }

HASH_CAP = 16 * 1024 * 1024

def _file_facts(path, roots):
    """(confidence, facts) for a recorded file, in the content route's
    check order. Outside the roots is 'external' and is not opened;
    the never-served set is not opened either. The hash names the bytes
    as they are now -- it cannot prove who wrote them."""
    if not path or not os.path.isfile(path):
        return "partial", {"available": False, "sha256": None}
    if not _confined(path, roots):
        return "external", {"available": True, "sha256": None,
                            "note": "outside the allowed roots; not read"}
    if _denied(path):
        return "partial", {"available": True, "sha256": None,
                           "note": "in the never-served set; not read"}
    size = os.path.getsize(path)
    facts = {"available": True, "size": size,
             "file_mtime": int(os.path.getmtime(path)), "sha256": None}
    if size > HASH_CAP:
        facts["note"] = f"larger than the {HASH_CAP}-byte hash cap"
        return "partial", facts
    h = _hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    facts["sha256"] = h.hexdigest()
    return "partial", facts

def output_provenance(task_id, output_id):
    """Record-level provenance for one output id: every run that
    recorded the same path (across tasks), the earliest as origin and
    the latest as last recorder -- recorder, not proven writer -- plus
    a confidence the evidence supports. (http_status, payload)."""
    con = _con()
    row = con.execute("SELECT * FROM tasks WHERE id = ?",
                      (task_id,)).fetchone()
    if row is None:
        con.close()
        return 404, {"ok": False, "error": "task not found"}
    task = dict(row)
    kind, _, rest = (output_id or "").partition(":")
    base = {"output_id": output_id, "task_id": task_id, "kind": kind,
            "span_provenance": None,
            "basis": "store records plus the file as it is now;"
                     " no per-span or per-edit record exists"}
    if kind == "art":
        run_id, _, idx = rest.rpartition(":")
        runs = [dict(r) for r in con.execute(
            "SELECT * FROM task_runs ORDER BY id")]
        con.close()
        run = next((r for r in runs if str(r["id"]) == run_id
                    and r["task_id"] == task_id), None)
        arts = _parse_meta(run.get("metadata")).get("artifacts") \
            if run else None
        try:
            i = int(idx)
        except ValueError:
            i = -1
        if not isinstance(arts, list) or not (0 <= i < len(arts)) \
                or not isinstance(arts[i], str):
            return 404, {"ok": False, "error": "output not found"}
        path = arts[i]
        norm = os.path.normcase(os.path.normpath(path))
        refs = []
        for r in runs:
            for a in _parse_meta(r.get("metadata")).get("artifacts") or []:
                if isinstance(a, str) and \
                        os.path.normcase(os.path.normpath(a)) == norm:
                    refs.append({
                        "task_id": r["task_id"], "run_id": r["id"],
                        "profile": r.get("profile"),
                        "recorded_at": r.get("ended_at")
                        or r.get("started_at"),
                        "outcome": r.get("outcome") or r.get("status")})
                    break
        refs.sort(key=lambda x: (_ts(x["recorded_at"]), x["run_id"]))
        roots = [r for r in (task.get("workspace_path"),) if r] + \
            list(CONTENT_ROOTS)
        confidence, facts = _file_facts(path, roots)
        return 200, {"ok": True, **base, "title": os.path.basename(path),
                     "confidence": confidence, **facts,
                     "origin": refs[0] if refs else None,
                     "last_recorded_by": refs[-1] if refs else None,
                     "contributors": sorted({x["profile"] for x in refs
                                             if x["profile"]}),
                     "references": refs}
    if kind == "sum":
        run_row = con.execute(
            "SELECT * FROM task_runs WHERE task_id = ? AND id = ?",
            (task_id, rest)).fetchone()
        con.close()
        if run_row is None:
            return 404, {"ok": False, "error": "output not found"}
        run = dict(run_row)
        text = _run_text(run, _parse_meta(run.get("metadata")))
        if not text:
            return 404, {"ok": False, "error": "output not found"}
        data = text.encode("utf-8", "replace")
        ref = {"task_id": task_id, "run_id": run["id"],
               "profile": run.get("profile"),
               "recorded_at": run.get("ended_at") or run.get("started_at"),
               "outcome": run.get("outcome") or run.get("status")}
        return 200, {"ok": True, **base, "title": "Run summary",
                     "confidence": "verified", "available": True,
                     "size": len(data),
                     "sha256": _hashlib.sha256(data).hexdigest(),
                     "origin": ref, "last_recorded_by": ref,
                     "contributors": [run["profile"]]
                     if run.get("profile") else [],
                     "references": [ref]}
    if kind == "att":
        try:
            att = con.execute(
                "SELECT * FROM task_attachments"
                " WHERE task_id = ? AND id = ?",
                (task_id, rest)).fetchone()
        except sqlite3.Error:
            att = None
        con.close()
        if att is None:
            return 404, {"ok": False, "error": "output not found"}
        a = dict(att)
        confidence, facts = _file_facts(a.get("stored_path") or "",
                                        [ATTACH_ROOT])
        ref = {"task_id": task_id, "run_id": None,
               "profile": a.get("uploaded_by"),
               "recorded_at": a.get("created_at"), "outcome": None}
        return 200, {"ok": True, **base,
                     "title": a.get("filename"), "confidence": confidence,
                     **facts, "origin": ref, "last_recorded_by": ref,
                     "contributors": [a["uploaded_by"]]
                     if a.get("uploaded_by") else [],
                     "references": [ref]}
    if kind == "log" and rest == task_id:
        con.close()
        confidence, facts = _file_facts(
            os.path.join(LOG_ROOT, task_id + ".log"), [LOG_ROOT])
        if not facts["available"]:
            return 410, {"ok": False,
                         "error": "output file no longer exists"}
        return 200, {"ok": True, **base, "title": "Run log",
                     "confidence": confidence, **facts, "origin": None,
                     "last_recorded_by": None, "contributors": [],
                     "references": [],
                     "note": "attributed by the per-task log path"
                             " convention only; no run recorded it"}
    con.close()
    return 404, {"ok": False, "error": "output not found"}

PLUGINS_ROOT = os.environ.get("BRIDGE_PLUGINS_ROOT", "").strip() \
    or os.path.join(HOME, "plugins")

def _plugin_manifest(path):
    """Top-level scalar fields of a plugin.yaml, without a YAML
    dependency. Only the named fields, only single-line scalars: a
    folded description is skipped rather than half-parsed, and nothing
    under env/dependency sections is ever read into the response."""
    out = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read(64 * 1024).splitlines()
    except OSError:
        return out
    for line in lines:
        m = re.match(r"^(name|label|kind|version|author|homepage|"
                     r"description):\s*(.+?)\s*$", line)
        if not m or m.group(2) in (">", "|", ">-", "|-"):
            continue
        out[m.group(1)] = m.group(2).strip("\"'")[:300]
    return out

def addons():
    """Official-tier plugins actually present, per the installer's own
    metadata. No metadata, no list: an honest unknown, never a
    hardcoded catalogue. Enabled/configured is null -- the only source
    is the agent config, which also holds secrets and which the bridge
    does not parse."""
    meta_path = os.path.join(PLUGINS_ROOT, ".install-metadata.json")
    try:
        with open(meta_path, encoding="utf-8") as f:
            meta = json.load(f)
        if not isinstance(meta, dict):
            raise ValueError("install metadata is not an object")
    except (OSError, ValueError):
        return {"addons": [], "source_status": "unknown",
                "basis": "installer metadata unreadable or absent;"
                         " nothing is claimed"}
    out = []
    for name, entry in sorted(meta.items()):
        if not isinstance(entry, dict):
            continue
        catalog = entry.get("catalog") or {}
        if catalog.get("tier") != "official":
            continue
        plugin_dir = os.path.join(PLUGINS_ROOT, name)
        if not os.path.isdir(plugin_dir):
            continue
        manifest = _plugin_manifest(
            os.path.join(plugin_dir, "plugin.yaml"))
        out.append({
            "id": name, "tier": "official", "installed": True,
            "enabled": None, "configured": None,
            "name": manifest.get("name") or name,
            "label": manifest.get("label"),
            "kind": manifest.get("kind"),
            "version": manifest.get("version"),
            "author": manifest.get("author"),
            "homepage": manifest.get("homepage"),
            "description": manifest.get("description"),
            "catalog_repo": catalog.get("repo"),
            "catalog_sha": catalog.get("sha"),
            "pinned": entry.get("pinned"),
        })
    try:
        present = [n for n in os.listdir(PLUGINS_ROOT)
                   if os.path.isdir(os.path.join(PLUGINS_ROOT, n))]
    except OSError:
        present = []
    return {"addons": out, "source_status": "installer-metadata",
            "unverified_present_count":
                len([n for n in present
                     if n not in {a["id"] for a in out}]),
            "basis": "official tier in the installer's metadata and"
                     " present on disk; enabled/configured is not"
                     " exposed by a source the bridge may read"}


# Browser origins allowed to call this bridge, from BRIDGE_ALLOWED_ORIGINS
# (comma-separated, e.g. "https://app.example.com,https://other.example").
# Unset keeps the earlier behaviour of allowing any origin. Native apps are
# not browsers and are unaffected either way.
#
# Only entries shaped like an origin (scheme://host[:port], nothing else)
# are kept, so no configured value can carry a line break or other header
# syntax. The response header is always written from this table, never from
# the request: the caller's Origin is used only to look an entry up.
_ORIGIN_RE = re.compile(r"\Ahttps?://[A-Za-z0-9.\-\[\]:]{1,253}\Z")

def _allowed_origins(raw):
    table = {}
    for entry in raw.split(","):
        origin = entry.strip().rstrip("/")
        if origin and _ORIGIN_RE.match(origin):
            table[origin] = origin
    return table

ALLOWED_ORIGINS = _allowed_origins(os.environ.get("BRIDGE_ALLOWED_ORIGINS", ""))
ORIGIN_ALLOWLIST_SET = bool(os.environ.get("BRIDGE_ALLOWED_ORIGINS", "").strip())


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _cors(self):
        if not ORIGIN_ALLOWLIST_SET:
            self.send_header("Access-Control-Allow-Origin", "*")
        else:
            # An allowlist is configured: name the caller's origin only when
            # it is on the list. Any other page gets no allow header, so its
            # browser refuses to let it read the response. A list with no
            # usable entry allows no browser origin at all, rather than
            # falling back to the wildcard.
            self.send_header("Vary", "Origin")
            headers = getattr(self, "headers", None)
            requested = (headers.get("Origin") if headers is not None else "") or ""
            allowed = ALLOWED_ORIGINS.get(requested)
            if allowed is not None:
                self.send_header("Access-Control-Allow-Origin", allowed)
        self.send_header(
            "Access-Control-Allow-Headers",
            "X-Bridge-Token, X-Device-Credential, Content-Type, Last-Event-ID, Idempotency-Key")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Max-Age", "86400")
    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()
    def _device_credential_headers(self):
        return self.headers.get_all("X-Device-Credential") or []
    def _has_device_credential(self):
        return bool(self._device_credential_headers())
    def _authorize_device(self, method, u):
        """Authorize a request carrying X-Device-Credential.

        Returns the active device_id on success, or None after sending an
        error response. When the header is present it governs: never falls
        back to legacy auth, and refuses requests that also put a token or
        credential in the query string (case-insensitive). Credentials and
        their lengths are never logged or echoed.
        """
        raw_q = parse_qs(u.query, keep_blank_values=True)
        if any(k.lower() in _DEVICE_QUERY_PARAMS for k in raw_q):
            self._json(
                {"ok": False,
                 "error": "device credentials belong in the "
                          "X-Device-Credential header, never in the URL"},
                400)
            return None
        headers = self._device_credential_headers()
        if len(headers) != 1:
            self._json({"ok": False, "error": "unauthorized"}, 401)
            return None
        store, status, record = _lookup_device_credential(headers[0])
        if _pairing is None or status != _pairing.DEVICE_ACTIVE or record is None:
            self._json({"ok": False, "error": "unauthorized"}, 401)
            return None
        route_class = classify_route(method, u.path)
        if route_class == ROUTE_READ:
            allowed = record.scope in (_pairing.SCOPE_READ, _pairing.SCOPE_CONTROLS)
        elif route_class == ROUTE_CONTROLS:
            allowed = record.scope == _pairing.SCOPE_CONTROLS
        else:
            allowed = False
        if not allowed:
            self._json({"ok": False, "error": "forbidden"}, 403)
            return None
        _touch_device_best_effort(store, record.device_id)
        return record.device_id
    def _auth(self, q, raw_query=""):
        """Legacy shared-token check: the X-Bridge-Token header only. The
        query string is never consulted, so a token placed in a URL does
        not authenticate. A failure logs that it happened and nothing
        about either token, not even a length."""
        ok = _token_matches(self.headers.get("X-Bridge-Token") or "")
        if not ok:
            print("AUTH FAIL", flush=True)
        return ok
    def _native_push_auth(self, q):
        if "token" in q:
            self._json(
                {"ok": False,
                 "error": "use the X-Bridge-Token header, never a URL token"},
                400)
            return False
        got = self.headers.get("X-Bridge-Token") or ""
        if not _token_matches(got):
            self._json({"ok": False, "error": "unauthorized"}, 401)
            return False
        return True
    def _json(self, obj, code=200, extra_headers=None):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self._cors()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        for name, value in (extra_headers or ()):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)
    def _spine(self, u, q, device_id=None):
        """Argon Phase 0 event spine routes. Header-only auth, on
        purpose: a stream URL is long-lived and gets logged, cached and
        copied, so the bridge token never travels in one. The older
        routes keep their existing auth forms unchanged."""
        if device_id is None:
            if "token" in q:
                return self._json(
                    {"ok": False,
                     "error": "spine routes take the token in the "
                              "X-Bridge-Token header, never in the URL"}, 400)
            got = self.headers.get("X-Bridge-Token") or ""
            if not _token_matches(got):
                return self._json({"ok": False, "error": "unauthorized"}, 401)
        SPINE.ensure_started()
        SPINE.poll_once()
        if not SPINE.loaded:
            return self._json(
                {"ok": False, "error": "event store unavailable",
                 "detail": SPINE.last_error}, 503)
        if u.path == "/api/spine/snapshot":
            return self._json(SPINE.snapshot())
        if u.path not in ("/api/spine/events", "/api/spine/stream"):
            return self._json({"ok": False, "error": "not found"}, 404)
        # Cursor: Last-Event-ID (the SSE resume header) wins over ?after=.
        raw = self.headers.get("Last-Event-ID")
        if raw is None or raw == "":
            raw = q.get("after", [""])[0]
        if raw == "" and u.path == "/api/spine/stream":
            after = SPINE.bounds()["head_seq"]  # live only; see hello
        else:
            try:
                after = int(raw)
            except (TypeError, ValueError):
                return self._json(
                    {"ok": False,
                     "error": "after / Last-Event-ID must be an integer "
                              "seq"}, 400)
            if after < 0:
                return self._json(
                    {"ok": False, "error": "seq must not be negative"}, 400)
        problem = SPINE.cursor_problem(after, q.get("stream_id", [""])[0])
        if problem is not None:
            return self._json(problem, 409)
        if u.path == "/api/spine/events":
            try:
                limit = int(q.get("limit", ["500"])[0])
            except ValueError:
                limit = 500
            limit = max(1, min(limit, 1000))
            events = SPINE.events_after(after, limit)
            b = SPINE.bounds()
            return self._json(
                {"ok": True, **b, "events": events,
                 "next_after": events[-1]["seq"] if events else after,
                 "has_more": bool(events)
                 and events[-1]["seq"] < b["head_seq"]})
        return self._spine_stream(after, device_id=device_id)
    def _spine_stream(self, after, device_id=None):
        """Server-Sent Events over the ring. Bounded on every side: a
        capped number of concurrent streams, a socket write timeout so
        a client that stops reading is dropped, and an explicit
        snapshot_required (then close) if the ring ever laps a slow
        client -- never a silent gap. Device-authenticated streams also
        recheck revocation by device_id on a bounded interval and before
        delivering events, closing immediately if revoked or unreadable."""
        if not SPINE.stream_slots.acquire(blocking=False):
            return self._json(
                {"ok": False, "error": "too many event streams"}, 503)
        try:
            self.connection.settimeout(10)
            self.send_response(200)
            self._cors()
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("X-Accel-Buffering", "no")
            self.end_headers()
            def send(text):
                self.wfile.write(text.encode())
                self.wfile.flush()
            def send_event(name, obj, seq=None):
                lines = []
                if seq is not None:
                    lines.append(f"id: {seq}")
                lines.append(f"event: {name}")
                lines.append("data: " + json.dumps(obj))
                send("\n".join(lines) + "\n\n")
            send_event("hello", {"ok": True, **SPINE.bounds(),
                                 "after": after,
                                 "heartbeat_seconds":
                                     SPINE_HEARTBEAT_SECONDS})
            last_write = time.monotonic()
            last_auth_check = last_write
            wait_cap = (
                min(SPINE_HEARTBEAT_SECONDS, DEVICE_STREAM_RECHECK_SECONDS, 1.0)
                if device_id is not None
                else min(SPINE_HEARTBEAT_SECONDS, 1.0)
            )
            while True:
                with SPINE.cond:
                    problem = None
                    if SPINE.ring and after < SPINE.ring[0]["seq"] - 1:
                        problem = {"ok": False,
                                   "error": "snapshot_required",
                                   "reason": "the retained event buffer "
                                             "lapped this stream"}
                    events = [e for e in SPINE.ring
                              if e["seq"] > after][:500]
                    if not events and problem is None:
                        SPINE.cond.wait(timeout=wait_cap)
                        events = [e for e in SPINE.ring
                                  if e["seq"] > after][:500]
                if device_id is not None:
                    now = time.monotonic()
                    if events or problem is not None or \
                            now - last_auth_check >= DEVICE_STREAM_RECHECK_SECONDS:
                        if not _device_is_active(device_id):
                            return
                        last_auth_check = now
                if problem is not None:
                    send_event("snapshot_required",
                               {**problem, **SPINE.bounds()})
                    return
                for ev in events:
                    send_event("kanban", ev, seq=ev["seq"])
                    after = ev["seq"]
                    last_write = time.monotonic()
                if not events and \
                        time.monotonic() - last_write \
                        >= SPINE_HEARTBEAT_SECONDS:
                    send(f": heartbeat {after}\n\n")
                    last_write = time.monotonic()
        except (BrokenPipeError, ConnectionResetError, TimeoutError,
                OSError):
            return  # client went away or stopped reading; slot freed below
        finally:
            SPINE.stream_slots.release()
    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if u.path == "/api/health":
            b = board()
            return self._json(health_payload(b["counts"]))
        device_id = None
        if self._has_device_credential():
            device_id = self._authorize_device("GET", u)
            if device_id is None:
                return
        if u.path.startswith("/api/spine/"):
            return self._spine(u, q, device_id=device_id)
        if u.path in ("/api/pressure", "/api/addons") or \
                u.path.endswith("/provenance"):
            if device_id is None:
                # Argon 1/2 routes: header-only, like the spine.
                if "token" in q:
                    return self._json(
                        {"ok": False,
                         "error": "this route takes the token in the "
                                  "X-Bridge-Token header, never in the URL"},
                        400)
                got = self.headers.get("X-Bridge-Token") or ""
                if not _token_matches(got):
                    return self._json({"ok": False, "error": "unauthorized"},
                                      401)
            if u.path == "/api/pressure":
                return self._json({"ok": True, **pressure()})
            if u.path == "/api/addons":
                return self._json({"ok": True, **addons()})
            parts = [x for x in u.path.split("/") if x]
            if len(parts) == 6 and parts[:2] == ["api", "task"] \
                    and parts[3] == "outputs":
                code, payload = output_provenance(
                    parts[2], unquote(parts[4]))
                return self._json(payload, code)
            return self._json({"ok": False, "error": "not found"}, 404)
        if device_id is None and not self._auth(q, u.query):
            return self._json({"ok": False, "error": "unauthorized"}, 401)
        if u.path == "/api/board":
            self._json({"ok": True, **board()})
        elif u.path == "/api/push/key":
            if not VAPID_PUBLIC_KEY:
                self._json({"ok": False,
                            "error": "push is not configured on this bridge"}, 503)
            else:
                self._json({"ok": True, "vapid_public_key": VAPID_PUBLIC_KEY})
        elif u.path == "/api/push/status":
            self._json({"ok": True, "subscriptions": push_count(),
                        "vapid_configured": bool(VAPID_PUBLIC_KEY)})
        elif u.path == "/api/agents":
            self._json({"ok": True, "agents": agents()})
        elif u.path == "/api/events":
            try:
                limit = int(q.get("limit", ["100"])[0])
            except ValueError:
                limit = 100
            try:
                before = int(q.get("before", [""])[0]) if q.get("before", [""])[0] else None
            except ValueError:
                before = None
            self._json({"ok": True, **board_events(limit, before)})
        elif u.path == "/api/outputs":
            try:
                limit = int(q.get("limit", ["100"])[0])
            except ValueError:
                limit = 100
            before = q.get("before", [""])[0] or None
            self._json({"ok": True, **board_outputs(limit, before)})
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
            elif sub == "outputs":
                if len(parts) >= 5:
                    code, payload = output_content(task_id, unquote(parts[4]))
                    self._json(payload, code)
                else:
                    items = task_outputs(task_id)
                    if items is None:
                        self._json({"ok": False, "error": "task not found"}, 404)
                    else:
                        self._json({"ok": True, "outputs": items})
            else:
                self._json({"ok": False, "error": "not found"}, 404)
        elif u.path == "/api/health":
            b = board()
            self._json(health_payload(b["counts"]))
        else:
            self._json({"ok": False, "error": "not found"}, 404)
    def _read_json(self):
        """Parsed JSON request body as a dict; {} for an empty body,
        None for a body that is present but not a JSON object."""
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            return None
        if n < 0 or n > MAX_JSON_BODY_BYTES:
            return None
        raw = self.rfile.read(n) if n > 0 else b""
        if not raw:
            return {}
        try:
            data = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None
        return data if isinstance(data, dict) else None
    def _read_native_push_json(self):
        if self.headers.get_content_type() != "application/json":
            return None
        try:
            length = int(self.headers.get("Content-Length") or "")
        except ValueError:
            return None
        if length < 1 or length > 4096:
            return None
        raw = self.rfile.read(length)
        if len(raw) != length:
            return None
        try:
            body = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None
        return body if isinstance(body, dict) else None
    def _push_subscribe(self):
        body = self._read_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        endpoint, p256dh, auth, err = validate_subscription(body)
        if err:
            return self._json({"ok": False, "error": err}, 400)
        created, n = push_subscribe(endpoint, p256dh, auth)
        return self._json({"ok": True, "created": created,
                           "subscriptions": n})
    def _push_unsubscribe(self):
        body = self._read_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        endpoint = body.get("endpoint")
        if not isinstance(endpoint, str) or not endpoint:
            return self._json({"ok": False, "error": "endpoint is required"}, 400)
        removed, n = push_remove(endpoint)
        return self._json({"ok": True, "removed": removed,
                           "subscriptions": n})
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
    def _task_review(self, task_id, verb):
        """Answer a task that waits in ``review``: finish it (approve) or
        return it to the agent that did the work (send-back). A blocked
        task is answered with a comment and unblock instead, so any other
        status is refused before anything is written. The person's words
        are recorded first; if that fails, the task is left alone."""
        detail = task_detail(task_id)
        if detail is None:
            return self._json({"ok": False, "error": "task not found"}, 404)
        body = self._read_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        text = (body.get("text") or "").strip()
        if verb == "send-back" and not text:
            return self._json({"ok": False, "error": "text is required"}, 400)
        status = detail["task"].get("status")
        if status != "review":
            return self._json({"ok": False, "status": status,
                               "error": "the task is not waiting for review"}, 409)
        if text:
            ok, out = run_kanban(["hermes", "kanban", "comment", task_id, text])
            if not ok:
                return self._json({"ok": False, "task_id": task_id,
                                   "comment_saved": False,
                                   "error": "the note could not be saved",
                                   "output": out})
        if verb == "approve":
            args = ["hermes", "kanban", "complete", task_id]
        else:
            args = ["hermes", "kanban", "reopen-review", task_id]
        ok, out = run_kanban(args)
        response = {"ok": ok, "task_id": task_id,
                    "comment_saved": bool(text), "output": out}
        if not ok:
            response["error"] = "the board did not accept the change"
        return self._json(response)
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
    def _read_pairing_json(self):
        """Strict JSON object reader for /api/pairing/* routes.

        Requires application/json, an explicit bounded Content-Length
        (exactly one ASCII 1*DIGIT value, 1..MAX_PAIRING_BODY_BYTES), one
        Content-Type field, no Transfer-Encoding, and no duplicate JSON
        keys. Socket reads have a deadline; incomplete bodies close the
        connection. Returns None on any violation.
        """
        if self.headers.get_all("Transfer-Encoding"):
            return None
        content_types = self.headers.get_all("Content-Type") or []
        if (len(content_types) != 1
                or self.headers.get_content_type().lower() != "application/json"):
            return None
        content_lengths = self.headers.get_all("Content-Length") or []
        if len(content_lengths) != 1:
            return None
        raw_length = content_lengths[0].strip(" \t")
        if re.fullmatch(r"[0-9]+", raw_length, re.ASCII) is None:
            return None
        length = 0
        for digit in raw_length:
            length = length * 10 + (ord(digit) - ord("0"))
            if length > MAX_PAIRING_BODY_BYTES:
                return None
        if length < 1 or length > MAX_PAIRING_BODY_BYTES:
            return None
        old_timeout = self.connection.gettimeout()
        deadline = time.monotonic() + PAIRING_BODY_READ_TIMEOUT_SECONDS
        chunks = []
        remaining = length
        try:
            while remaining:
                budget = deadline - time.monotonic()
                if budget <= 0:
                    self.close_connection = True
                    return None
                self.connection.settimeout(budget)
                # read1 performs at most one underlying read, allowing us to
                # recompute the total deadline after every slow-drip chunk.
                chunk = self.rfile.read1(min(remaining, 1024))
                if not chunk:
                    self.close_connection = True
                    return None
                chunks.append(chunk)
                remaining -= len(chunk)
                if time.monotonic() >= deadline:
                    self.close_connection = True
                    return None
        except (TimeoutError, OSError):
            self.close_connection = True
            return None
        finally:
            if not self.close_connection:
                self.connection.settimeout(old_timeout)
        raw = b"".join(chunks)
        try:
            body = json.loads(
                raw.decode("utf-8"),
                object_pairs_hook=_no_duplicate_json_keys)
        except (ValueError, UnicodeDecodeError, RecursionError):
            return None
        return body if isinstance(body, dict) else None
    def _pairing_json(self, obj, code=200, extra_headers=None):
        headers = [("Cache-Control", "no-store")]
        if extra_headers:
            headers.extend(extra_headers)
        return self._json(obj, code, extra_headers=headers)
    def _pairing_preflight(self, route_path):
        """Apply rate limit and require the exact origin-form route path."""
        source = self.client_address[0] if self.client_address else "unknown"
        allowed, retry_after = PAIRING_LIMITER.allow(source)
        if not allowed:
            self._pairing_json(
                {"ok": False, "error": "too many pairing requests"},
                429,
                extra_headers=[("Retry-After", str(retry_after))])
            return False
        request_parts = self.raw_requestline.rstrip(b"\r\n").split()
        original_target = request_parts[1] if len(request_parts) >= 2 else None
        if original_target != route_path.encode("ascii"):
            self._pairing_json(
                {"ok": False,
                 "error": "pairing request path is not supported"},
                400)
            return False
        return True
    def _pairing_claim(self):
        if not self._pairing_preflight("/api/pairing/claim"):
            return
        body = self._read_pairing_json()
        if body is None:
            return self._pairing_json(
                {"ok": False, "error": "invalid request body"}, 400)
        if (set(body) != _PAIRING_CLAIM_KEYS
                or not all(isinstance(body[k], str) for k in _PAIRING_CLAIM_KEYS)):
            return self._pairing_json(
                {"ok": False, "error": "invalid request body"}, 400)
        if _pairing is None or not PAIRING_DB:
            return self._pairing_json(
                {"ok": False, "error": "pairing claim refused"}, 401)
        try:
            store = _pairing.PairingStore.open_existing(PAIRING_DB)
        except (ValueError, sqlite3.Error, OSError):
            return self._pairing_json(
                {"ok": False, "error": "pairing claim refused"}, 401)
        try:
            claim = store.claim(
                body["pairing_id"], body["code"], body["device_label"])
        except ValueError:
            return self._pairing_json(
                {"ok": False, "error": "pairing claim refused"}, 401)
        except (sqlite3.Error, OSError):
            return self._pairing_json(
                {"ok": False, "error": "pairing claim refused"}, 401)
        if claim is None:
            return self._pairing_json(
                {"ok": False, "error": "pairing claim refused"}, 401)
        return self._pairing_json({
            "ok": True,
            "pairing_id": claim.pairing_id,
            "claim_secret": claim.claim_secret.reveal(),
            "state": _pairing.STATE_CLAIMED,
        })
    def _pairing_collect(self):
        if not self._pairing_preflight("/api/pairing/collect"):
            return
        body = self._read_pairing_json()
        if body is None:
            return self._pairing_json(
                {"ok": False, "error": "invalid request body"}, 400)
        if (set(body) != _PAIRING_COLLECT_KEYS
                or not all(isinstance(body[k], str) for k in _PAIRING_COLLECT_KEYS)):
            return self._pairing_json(
                {"ok": False, "error": "invalid request body"}, 400)
        if _pairing is None or not PAIRING_DB:
            return self._pairing_json(
                {"ok": False, "error": "pairing collect refused"}, 401)
        try:
            store = _pairing.PairingStore.open_existing(PAIRING_DB)
            collected = store.collect(body["pairing_id"], body["claim_secret"])
        except (ValueError, sqlite3.Error, OSError):
            return self._pairing_json(
                {"ok": False, "error": "pairing collect refused"}, 401)
        if collected is None:
            return self._pairing_json(
                {"ok": False, "error": "pairing collect refused"}, 401)
        return self._pairing_json({
            "ok": True,
            "device_id": collected.device_id,
            "credential": collected.credential.reveal(),
            "label": collected.label,
            "scope": collected.scope,
        })
    def do_POST(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        if u.path == "/api/pairing/claim" or self.path.startswith("/api/pairing/claim;"):
            return self._pairing_claim()
        if u.path == "/api/pairing/collect" or self.path.startswith("/api/pairing/collect;"):
            return self._pairing_collect()
        if self._has_device_credential():
            if self._authorize_device("POST", u) is None:
                return
        elif not self._auth(q, u.query):
            return self._json({"ok": False, "error": "unauthorized"}, 401)
        if u.path == "/api/dispatch":
            key, error = dispatch_idempotency_key(self.headers)
            if error:
                return self._json({"ok": False, "error": error}, 400)
            if key is not None:
                status, response = run_idempotent_dispatch(key)
                return self._json(response, status)
            status, response = run_dispatch()
            self._json(response, status)
        elif u.path == "/api/tasks":
            self._create_task()
        elif u.path == "/api/push/subscribe":
            self._push_subscribe()
        elif u.path == "/api/push/unsubscribe":
            self._push_unsubscribe()
        else:
            m = re.fullmatch(r"/api/tasks/([^/]+)/(" + "|".join(TASK_VERBS) + ")", u.path)
            if m and m.group(2) == "stop":
                self._task_stop(m.group(1))
            elif m and m.group(2) in ("approve", "send-back"):
                self._task_review(m.group(1), m.group(2))
            elif m:
                self._task_write(m.group(1), m.group(2))
            else:
                self._json({"ok": False, "error": "not found"}, 404)
    def do_PUT(self):
        u = urlparse(self.path); q = parse_qs(u.query, keep_blank_values=True)
        device_id = None
        if self._has_device_credential():
            device_id = self._authorize_device("PUT", u)
            if device_id is None:
                return
        elif not self._native_push_auth(q):
            return
        if u.path != "/api/push/subscription":
            return self._json({"ok": False, "error": "not found"}, 404)
        if _native_push is None:
            return self._json(
                {"ok": False,
                 "error": "notifications are not installed on this bridge"},
                501)
        body = self._read_native_push_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        subscription, error = validate_native_push_registration(body)
        if error:
            return self._json({"ok": False, "error": error}, 400)
        native_push_subscribe(subscription, device_id)
        # Say whether anything will arrive, so the app never promises more.
        return self._json(
            {"registered": True, "sending": NATIVE_PUSH_SENDING})
    def do_DELETE(self):
        u = urlparse(self.path); q = parse_qs(u.query, keep_blank_values=True)
        if self._has_device_credential():
            if self._authorize_device("DELETE", u) is None:
                return
        elif not self._native_push_auth(q):
            return
        if u.path != "/api/push/subscription":
            return self._json({"ok": False, "error": "not found"}, 404)
        if _native_push is None:
            return self._json(
                {"ok": False,
                 "error": "notifications are not installed on this bridge"},
                501)
        body = self._read_native_push_json()
        if body is None:
            return self._json({"ok": False, "error": "invalid JSON body"}, 400)
        identity, error = validate_native_push_removal(body)
        if error:
            return self._json({"ok": False, "error": error}, 400)
        native_push_remove(identity)
        return self._json({"registered": False})

if __name__ == "__main__":
    SPINE.ensure_started()
    if _native_push is not None:
        NATIVE_PUSH_SENDING = _native_push.start(
            PUSH_DB, DB, SPINE, _device_keeps_notifications)
    servers = []
    hosts = ["127.0.0.1"]
    tailnet_ip = os.environ.get("BRIDGE_TAILNET_IP", "").strip()
    if tailnet_ip:
        hosts.append(tailnet_ip)
    for host in hosts:
        srv = ThreadingHTTPServer((host, PORT), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        servers.append(srv)
        print(f"bridge listening on {host}:{PORT} token_configured={'yes' if TOKEN else 'no'}", flush=True)
    threading.Event().wait()
