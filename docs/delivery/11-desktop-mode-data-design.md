# 11 — Desktop-Mode Data Design (S1-10)

**Project Hermes · Sprint 1 · December 8, 2026 · Koda (direct read-only study)**
**Classification: VERIFIED (schema read live from the Surface, read-only SQLite URI)**

The Architect Team card for this study could not be issued (`hermes.exe` returns
Access denied from SSH sessions — MSIX ACL), so Koda performed the study directly
over SSH with Python `sqlite3` in read-only mode, exactly as PLAN.md's fallback
route prescribed. No writes were made to `kanban.db`.

## Source

`C:\Users\saulp\AppData\Local\hermes\kanban.db` on the Surface, read 2026-12-08
~03:10 CT. Live census at read time: tasks by status — done 14, todo 2, blocked 2
(18 tasks total).

## What actually exists

| Table | Rows | Carries |
|---|---|---|
| `tasks` | 18 | id, title, body, assignee, status, priority, created_by, created/started/completed_at, workspace_kind/path, branch_name, project_id, claim_lock/expires, tenant, result, idempotency_key, consecutive_failures, last_failure_error, current_run_id, current_step_key, skills, model/provider overrides, session_id, block_kind, block_recurrences, completion_contract |
| `task_runs` | 30 | id, task_id, profile, step_key, status, claim_lock/expires, worker_pid, started/ended_at, last_heartbeat_at, max_runtime_seconds, outcome, summary, error, metadata |
| `task_events` | 571 | id, task_id, run_id, kind, payload (JSON text), created_at — a full audit trail, ~31 events per task |
| `task_comments` | 4 | id, task_id, author, body, created_at — comments exist but are rarely used |
| `task_links` | 27 | parent_id → child_id — the decomposition graph |
| `task_attachments` | 0 | Schema exists (filename, stored_path, content_type, size, uploaded_by); no data yet |
| `kanban_notify_subs` | 0 | Schema exists (platform, chat_id, delivery_mode…); no subscriptions yet — Phase 3 relevant |

## What the DB can support (Desktop mode)

- **Request Detail (R-07): fully supportable.** One task row + its runs
  (profile, outcome, summary, error) + its events (571 rows of history) +
  comments + parent/children via `task_links` gives a complete detail view:
  timeline, attempts, failure reasons, result text, block kind/recurrences.
- **Agents view (R-06): supportable from `task_runs`.** Distinct profiles with
  per-profile run counts, outcomes, last activity (ended_at / heartbeat).
  There is no agents table — agent identity is the run's `profile` string plus
  the profile directories on disk; the bridge should join the two.
- **History/audit: supportable** from `task_events` (kind + payload + timestamps).

## What it cannot support

- **Attachments and notifications have schema but no data** — endpoints for them
  would return empty today; do not build UI that implies otherwise.
- **No per-agent capability/skills record in the DB** — skills live on `tasks`
  (per-task) and in profile folders/manifests, not in an agents table.
- **No full-text or pagination primitives** — the bridge must paginate events
  itself (571 rows now; unbounded growth per task).

## Endpoint sketches (bridge, all behind the existing token auth)

- `GET /api/task/:id` → task row + links (parent/children ids) + comment count.
- `GET /api/task/:id/runs` → runs ordered by started_at desc.
- `GET /api/task/:id/events?limit=&before=` → events, newest first, cursor by id.
- `GET /api/task/:id/comments` → comments ordered by created_at.
- `GET /api/agents` → aggregate over `task_runs`: profile, runs, done/failed
  counts, last_active; joined with on-disk profile list by the bridge.

All reads are single-DB, read-only-openable SQLite queries — no Hermes-internal
API is required, which keeps the bridge inside the sanctioned-path ADR (0001).

## Verification

Schema and row counts above were read live this run; the query script ran with
`mode=ro`. Status census matches the bridge `/api/health` counts read minutes
earlier (done 14 / todo 2 / blocked 2).
