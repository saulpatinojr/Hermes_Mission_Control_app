# Mission Control Bridge

The bridge is the Phase 0 connectivity proof between Hermes Mission Control
(the app) and the Hermes Kanban board on the Hermes host machine. It is a
single-file Python service (`bridge.py`, standard library only) that serves
the board read-only from `kanban.db` and exposes a small set of sanctioned
writes — the dispatcher nudge and the Phase 2 task controls — every one of
them executed through the supported Hermes CLI, never by writing the
database.

- **Source of truth:** this folder. The running copy is deployed on the
  host machine outside this repo and is kept in sync with `bridge.py` here
  (SHA-256 verified at sync time; see the S1-01 issue).
- **Port:** 8791
- **Binds:** `127.0.0.1` and the host's tailnet IP only. Nothing else.
  All other local services (the local inference servers, the gateway
  webapp) bind loopback only and are not reachable through the bridge.

## Routes

| Method | Path | Auth | Behavior |
|---|---|---|---|
| GET | `/api/health` | **Public** (no token) | `200 {"ok": true, "service": "mission-control-bridge", "counts": {<status>: n, ...}}`. Counts are computed live from the board. This public contract is deliberate (ADR 0002). |
| GET | `/` | Token | The Phase 0 spike page: a self-contained HTML board that polls `/api/board` every 5 s and offers a "Nudge dispatcher" button. Its fate (keep behind auth vs remove after Phase 1 acceptance) is decision D-02. |
| GET | `/api/board` | Token | `200 {"ok": true, "tasks": [...], "counts": {...}, "status_order": [...]}`. Tasks carry `id, title, status, assignee, tenant, created_at`, ordered by `created_at`. Statuses in order: `triage, todo, ready, running, blocked, review, done, archived`. |
| POST | `/api/dispatch` | Token | Runs `hermes kanban dispatch` (90 s timeout) and returns `{"ok": <exit code == 0>, "output": <last 400 chars>}`. |
| POST | `/api/tasks` | Token | Phase 2 create (deliverable 15): body `{"title", "assignee", "tenant"?, "idempotency_key"}`. The idempotency key is **mandatory** — a create without one is `400`. Runs `hermes kanban create` with `--idempotency-key`; `201 {"ok": true, "task_id": ...}`. Replaying the same key returns `200` with the original task id and `"idempotent_replay": true` instead of creating a duplicate. |
| POST | `/api/tasks/<id>/comment` | Token | Body `{"text", "author"?}` → `hermes kanban comment`. `404` for an unknown id, `400` without text. |
| POST | `/api/tasks/<id>/block` | Token | Body `{"reason"}` → `hermes kanban block` (Hold). `404`/`400` as above. |
| POST | `/api/tasks/<id>/unblock` | Token | → `hermes kanban unblock` (Retry / approve-and-resume). `404` for an unknown id. |
| POST | `/api/tasks/<id>/assign` | Token | Body `{"assignee"}` → `hermes kanban assign` (`none` unassigns). `404`/`400` as above. |
| POST | `/api/tasks/<id>/archive` | Token | → `hermes kanban archive` (Withdraw). `404` for an unknown id. |
| POST | `/api/tasks/<id>/stop` | Token | **Stop** (deliverable 17): the composite for a *running* task, executed as ONE server-side sequence — `hermes kanban reclaim` (if reclaim does not confirm termination, the task's `worker_bound` pid is terminated via a host-side helper), then immediately `hermes kanban block <id> "stopped from Mission Control"` before the dispatcher's next tick can respawn the requeued task. Success is reported only after re-reading the task: status `blocked` and no new run beyond a `blocked`-outcome absorption record. The response carries the sequence's evidence under `"stop"` (`reclaim`, `termination`, `block`, `final_status`, `latest_run`); any step that fails or does not hold returns `ok: false` with the precise reason — a stop is never painted from board state alone. `404` for an unknown id; a task that is not running gets `ok: false` with the reason (use Hold/Withdraw for those states). |

There is deliberately **no `/cancel` endpoint**: no cancel verb exists in
the Hermes kanban surface (deliverable 15). Hold is block, Withdraw is
archive, and neither is presented as cancellation; Stop is the composite
above, verified live in deliverable 17, and is labeled only as what it
does. Write responses follow the dispatch shape — `{"ok": <exit code == 0>, "task_id": ..., "output":
<last 400 chars>}` — with `400` for validation failures and `404` for
unknown task ids, after the usual `401` auth check. (Stop's response
carries its evidence object instead of `output`; see its row.)
| GET | `/api/task/<id>` | Token | Request Detail (S2-02): `200 {"ok": true, "task": {...full task row...}, "parents": [...ids], "children": [...ids], "comment_count": n, "run_count": n}`; `404` for an unknown id. |
| GET | `/api/task/<id>/runs` | Token | `200 {"ok": true, "runs": [...task_runs rows, newest first...]}`; `404` for an unknown id. |
| GET | `/api/task/<id>/events?limit=&before=` | Token | `200 {"ok": true, "events": [...newest first...], "next_before": <id or null>}`. `limit` defaults to 100 and is clamped to 1–500; `before` is an event-id cursor. JSON payloads are returned parsed; non-JSON payloads pass through as text. `404` for an unknown id. |
| GET | `/api/task/<id>/comments` | Token | `200 {"ok": true, "comments": [...oldest first...]}`; `404` for an unknown id. |
| GET | `/api/agents` | Token | Agents view (S2-02): `200 {"ok": true, "agents": [{"profile", "runs", "done", "failed", "last_active"}, ...]}` aggregated live from `task_runs`. |
| any | anything else | Token (checked first) | `404 {"ok": false, "error": "not found"}` after auth; `401` before it. |

## Auth model

- One shared token (Phase 0 model; hardening is designed in S1-04 and gated
  by decision D-02).
- The token is supplied to the process as the `BRIDGE_TOKEN` environment
  variable. It is never stored in this repo.
- Accepted forms, in precedence order: `?token=<token>` query parameter,
  then the `X-Bridge-Token` header. The Mission Control app uses the header
  only; the query form exists for the spike page.
- Failures return `401 {"ok": false, "error": "unauthorized"}` and log only
  the lengths of the presented and expected tokens — never their values.
- `GET /api/health` is the single public route (see table).

## CORS

Every response carries:

- `Access-Control-Allow-Origin: *`
- `Access-Control-Allow-Headers: X-Bridge-Token, Content-Type`
- `Access-Control-Allow-Methods: GET, POST, OPTIONS`
- `Access-Control-Max-Age: 86400`

`OPTIONS` preflight returns `204` with an empty body. The wildcard origin is
acceptable only because the service binds loopback + tailnet and every
non-health route requires the token; it is revisited in the S1-04 hardening
design.

## Data contract

- Reads open `kanban.db` (`%LOCALAPPDATA%\hermes\kanban.db`) through a
  SQLite read-only URI (`mode=ro`). The bridge never writes to the database.
- Writes happen only through the supported Hermes CLI: `POST /api/dispatch`
  → `hermes kanban dispatch`, and the Phase 2 endpoints → the `create`,
  `comment`, `block`, `unblock`, `assign`, and `archive` verbs (argv form,
  never a shell string). The one read the write path performs is resolving
  an idempotency key to its task id, through the same read-only connection.
- Stop is the single exception to "CLI only", by design and only as a
  fallback: if `reclaim` does not confirm termination, the bridge
  terminates the one `worker_bound` pid attributed from the task's runs /
  events (deliverables 16/17 — never `runs.worker_pid`) through a
  host-side OS call (`taskkill` on Windows, signals on POSIX), then
  blocks via the CLI as usual. If no such pid is attributable, Stop
  returns `ok: false` rather than guessing. The database is never
  written by any path.
- There is no publish, delete, direct status-edit, or cancel route, by
  construction.

## Configuration

| Variable | Meaning |
|---|---|
| `BRIDGE_TOKEN` | Shared bridge token. Supplied to the process through the environment (the launcher reads it from the user environment); never committed. |
| `BRIDGE_TAILNET_IP` | The host's tailnet address to bind in addition to loopback. When unset, the bridge binds loopback only. |
| `BRIDGE_DB` | Full path to the kanban database. Defaults to `%LOCALAPPDATA%\hermes\kanban.db`; the override exists for testing against fixture databases. |
| `BRIDGE_EXTRA_ROOTS` | Extra allowed roots for the outputs content route (path-separator separated), beyond the kanban store's own workspace/log/attachment roots and each task's recorded workspace. Defaults to the agent work areas (the team tree under the user profile) when unset. The profile root itself is never a root, and the never-served set is still refused inside every root. |

Port (8791) is a constant in `bridge.py`; the DB path defaults to a constant and can be overridden with `BRIDGE_DB`.

## Deployment & recovery

- Started on the host machine by a launcher script (`run-bridge.ps1`),
  which logs start/exit and the token length (never the token) to
  `bridge-run.log` beside it.
- Remote access from the mobile client is via **Tailscale Serve**, which
  publishes an HTTPS endpoint on the host's tailnet forwarding to
  `127.0.0.1:8791`.
- To restart: restart the launcher on the host, then verify
  `GET http://127.0.0.1:8791/api/health` returns `ok: true`.

## Contract tests

`contract_probe.py` (S1-05a, extended in S2-02 and for the Phase 2 write
endpoints) asserts the contract — public health, 401/200 board auth
behavior, CORS preflight, dispatch auth, 404 handling, the Request Detail
+ Agents endpoint shapes, and (with `BRIDGE_PROBE_WRITES=1`) the write
endpoints: per-endpoint anonymous 401s, create body validation, the
idempotent-create replay, and CLI-driven state visible on the board. It
exits non-zero on any drift:

```text
BRIDGE_TOKEN=<token> python3 contract_probe.py http://127.0.0.1:8791
```

The write probes mutate the board, so they are gated behind
`BRIDGE_PROBE_WRITES=1` and must only run against a fixture bridge.
`run_fixture_probe.py` builds that fixture — a throwaway `kanban.db`
plus a stub `hermes` CLI implementing the kanban verbs with their
documented state semantics (including reclaim's requeue and a
dispatcher tick that respawns requeued tasks) — runs the real bridge
against it, and runs the full probe (50 checks, incl. the composite
Stop: one POST ends blocked with no new run, and survives a dispatcher
tick that respawns a merely-reclaimed control task). It proves the
bridge's HTTP contract and CLI invocation; it does not prove the
installed Hermes build's CLI accepts exactly these flags, nor that
real dispatcher-tick timing matches the spike's — those verifications
belong to deployment on the Hermes host:

```text
python3 run_fixture_probe.py
```
