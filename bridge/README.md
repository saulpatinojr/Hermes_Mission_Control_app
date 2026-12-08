# Mission Control Bridge

The bridge is the Phase 0 connectivity proof between Hermes Mission Control
(the app) and the Hermes Kanban board on Saul's Surface. It is a single-file
Python service (`bridge.py`, standard library only) that serves the board
read-only from `kanban.db` and exposes exactly one sanctioned write: nudging
the Hermes dispatcher.

- **Source of truth:** this folder. The running copy lives at
  `C:\Users\saulp\mission-control-bridge\` on the Surface and must stay
  byte-identical to `bridge.py` here (SHA-256 verified at sync time; see the
  S1-01 issue).
- **Port:** 8791
- **Binds:** `127.0.0.1` and the Surface's tailnet IP only. Nothing else.
  All other Hermes services (llama :8080/:8081, dashboard :9119, Pixel
  Office :8113) bind loopback only and are not reachable through the bridge.

## Routes

| Method | Path | Auth | Behavior |
|---|---|---|---|
| GET | `/api/health` | **Public** (no token) | `200 {"ok": true, "service": "mission-control-bridge", "counts": {<status>: n, ...}}`. Counts are computed live from the board. This public contract is deliberate (ADR pending, S1-07). |
| GET | `/` | Token | The Phase 0 spike page: a self-contained HTML board that polls `/api/board` every 5 s and offers a "Nudge dispatcher" button. Its fate (keep behind auth vs remove after Phase 1 acceptance) is decision D-02. |
| GET | `/api/board` | Token | `200 {"ok": true, "tasks": [...], "counts": {...}, "status_order": [...]}`. Tasks carry `id, title, status, assignee, tenant, created_at`, ordered by `created_at`. Statuses in order: `triage, todo, ready, running, blocked, review, done, archived`. |
| POST | `/api/dispatch` | Token | Runs `hermes kanban dispatch` (90 s timeout) and returns `{"ok": <exit code == 0>, "output": <last 400 chars>}`. This is the bridge's only write path, and it writes only through the supported Hermes CLI. |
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
- Writes happen only via `POST /api/dispatch` → `hermes kanban dispatch`.
- There is no publish, delete, or status-edit route, by construction.

## Configuration

| Variable | Meaning |
|---|---|
| `BRIDGE_TOKEN` | Shared bridge token. Set inline only in the Surface's production `run-bridge.ps1` (never committed); the repo copy of the script reads it from the Windows user environment variable instead. |

Port (8791), binds, and the DB path are constants in `bridge.py`.

## Deployment & recovery

- Started by the **KodaBridge** scheduled task on the Surface, which runs
  `run-bridge.ps1`; the script logs start/exit and the token length (never
  the token) to `bridge-run.log` beside it.
- Remote access from the phone is via **Tailscale Serve**, which publishes
  `https://ltsurulta.taila0f99b.ts.net` → `127.0.0.1:8791`.
- To restart: end and re-run the KodaBridge task, then verify
  `GET http://127.0.0.1:8791/api/health` on the Surface returns `ok: true`.
- Known gap (S1-02): KodaBridge's trigger is a one-time past trigger, so the
  bridge does not yet restart automatically after a reboot + sign-in.

## Contract tests

`contract_probe.py` (S1-05a) asserts the live contract — public health,
401/200 board auth behavior, CORS preflight, dispatch auth, and 404
handling — and exits non-zero on any drift:

```text
BRIDGE_TOKEN=<token> python3 contract_probe.py http://127.0.0.1:8791
```
