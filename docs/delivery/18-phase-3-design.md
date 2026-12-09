# 18 — Phase 3 Design Package: Outputs & Notifications

**Project Hermes · Phase 3 · December 2026**
**Classification: DESIGN — inventory claims VERIFIED live (read-only) unless marked otherwise**

Phase 3 covers two requirements: **R-15** (outputs visibility + execution
history) and **R-16** (notifications: blocked, completed, approval-required,
failed, environment-unavailable). This package is the verified inventory and
design, in the pattern of the Phase 2 design package (deliverable 15). No
build starts from assumptions: every source named below was read live from
the kanban store or the current code.

## 1. Verified inventory of output sources

Live census of the kanban store at design time: **45 tasks** (29 done,
16 archived), **92 runs**, **2,302 task events**.

| Candidate source | Live evidence | Verdict |
|---|---|---|
| `tasks.result` | Empty on **45 of 45** tasks | **NOT a source.** Any design that reads task results would render an empty Outputs screen |
| `task_runs.summary` | **43 runs** carry a summary; **all 29 done tasks** have a completed run with a summary (30 completed runs; summaries average ~460 characters, longest ~1,100) | **PRIMARY SOURCE — VERIFIED.** The finished work's own summary text is the output |
| `task_events` kind `worker_result` (71 events) | Payload carries a short final-output fragment (sampled lengths ≤ ~110 characters) plus process fields | Teaser only — superseded by the run summary for the same work; not used |
| `task_attachments` | Schema exists (filename, stored path, content type, size, uploaded-by); **0 rows** | Schema-only, as found in deliverable 11. No file outputs exist; the UI must not imply they do |
| Task workspace files | Tasks carry a workspace kind (directory-backed 35, scratch 10) and, for some, a workspace path | **UNKNOWN as an output source.** File enumeration, lifetime (scratch workspaces are disposable), and path-safety are unverified. Deferred — not in the first build |
| Execution history (runs + events per task) | Already served by the bridge and rendered by Request Detail since Phase 2 | The history leg of R-15 is **already delivered**; Phase 3's remainder is outputs visibility |

### What an "output" is, precisely

An output is **the summary of a task's latest completed run**. That is the
only artifact the system reliably produces today. The app's existing output
shape maps cleanly onto it:

- `id` — the run's id (stable, unique per output)
- `title` — the producing task's title
- `producingAgent` — the run's profile
- `requestId` — the task's id (the Outputs screen and the Request Detail
  "related outputs" section already join on this)
- `preview` — the run summary text
- `status` — `ready` for a completed run on a done task. The shape's
  `approved` value has **no source** (no output-approval record exists) and
  must never be emitted; the outputs `approve` capability stays off, which
  also preserves the no-publishing gate.

## 2. Bridge design — outputs (all behind the existing token auth, read-only)

- `GET /api/outputs?limit=&before=` — outputs across all tasks, newest
  first, cursor-paginated by run id (the same cursor pattern as the
  per-task events endpoint). Each row joins its task for title and status.
- `GET /api/task/:id/outputs` — the same record shape for one task; backs
  Request Detail's related-outputs section with real data.

Both are single-store read-only queries of the kind the bridge already
serves — no agent-internal API is required, keeping the bridge inside the
sanctioned-path ADR (0001). The contract probe gains an outputs group:
anonymous 401, authenticated 200 with the record shape, cursor honored,
unknown task 404 on the per-task route.

## 3. App design — outputs

- The Desktop adapter's `listOutputs()` (today returns an empty list by
  construction) maps `/api/outputs` onto the existing output shape;
  Request Detail's related outputs come from `/api/task/:id/outputs`.
- Capability flags follow the Phase 2 enablement pattern:
  `outputs.list` and `outputs.preview` flip on **only after** the bridge
  leg is live and verified; `outputs.approve` stays off.
- The Outputs screen already renders this shape (cards, preview, related
  request link, publishing-disabled marker). The build updates its Desktop
  mode copy — it currently states the bridge exposes no outputs — and its
  empty state. Demo mode keeps its sample outputs, behind the Demo banner.
- Adapter unit tests extend the existing suite with the outputs mapping,
  mirroring the Phase 2 endpoint tests.

## 4. Verified inventory for notifications

- The event stream is the kanban store's `task_events` table: 2,302 events
  at design time. **Signal is a minority of the stream**: heartbeat events
  alone are 1,476 (64%), and internal lifecycle kinds (spawned, claimed,
  worker-bound, owner-admitted, promoted, respawn-guarded) make up most of
  the rest. Any notification design that forwards raw events would be
  noise; filtering is the design, not an optimization.
- Signal kinds counted live: `completed` 30, `blocked` 9, `crashed` 17,
  `gave_up` 7, `worker_lost` 5, `rate_limited` 27, `commented` 28,
  `reclaimed` 3. Blocked-event payloads carry kind / reason / recurrences /
  source status (keys verified live).
- `kanban_notify_subs` exists in schema (0 rows) with a per-task,
  chat-platform subscription model and a last-event-id cursor pattern. Its
  delivery model targets chat platforms, **not** the app — it is not reused
  for app notifications, but its monotonic event-id cursor pattern is the
  right model for the app's last-seen marker.
- **Correction to earlier shorthand:** the bridge has **no global event
  stream** today — only the per-task events endpoint. A global feed is a
  new bridge endpoint, designed below; nothing about it can be "reused."
- The app's service worker (offline shell) has **no push or notification
  handlers** (verified in the current code). No notification
  infrastructure exists yet on either side.

## 5. Notification design — the five R-16 classes

| R-16 class | Source | Notification-worthy? |
|---|---|---|
| Completed | `task_events` kind `completed` | Yes — terminal transition |
| Blocked | kind `blocked` (payload carries the block kind and reason) | Yes — terminal transition |
| Approval-required | kind `blocked` whose payload kind is the review-required block (the Phase 2 approval pattern) | Yes — presented as its own class, distinct from a generic block |
| Failed | kind `gave_up` (the terminal failure after retries) and `worker_lost` | Yes — terminal transitions only. `crashed` and `rate_limited` are **feed-only**: they are usually followed by recovery or by `gave_up`, and notifying on each would double-notify a single failure |
| Environment-unavailable | **Not a kanban event.** Derived on the app side when the bridge health check fails / the adapter transitions to offline | Yes — raised by the app, cleared on recovery |

### Delivery architecture — feed first, push as an enhancement

**V1 (the build): an in-app notification feed.**

- New bridge endpoint `GET /api/events?after=<event-id>&limit=` — global,
  newest-last by event id, **server-side filtered** to the signal kinds
  above (heartbeat and internal lifecycle kinds never leave the bridge).
- The app polls the feed while open and on resume, keeps its last-seen
  event id on-device, and derives the badge count and feed from events
  newer than the cursor. Environment-unavailable is synthesized locally
  per the table above.
- One notification per event id; the cursor is monotonic, so replays and
  re-polls cannot duplicate a notification.
- Acceptance: create each of the five conditions against a scratch tenant
  (complete a task, block one, block one review-required, force a
  give-up, stop the bridge) and observe exactly one feed entry per class.

**V2 (optional, gated): Web Push.** A push handler in the service worker,
a subscription stored bridge-side, and a small sender holding a push
key pair would let notifications arrive while the app is closed. That is
a new credential and a new always-on sender, and on the phone platform it
additionally requires the installed-PWA + permission flow — so it is a
separate decision for the project owner (register D-06), not part of the
V1 build. The feed satisfies R-16's delivery requirement in-app; push is
an enhancement, never a silent addition.

## 6. Work packages (backlog Sprint 3)

| ID | Package | Owner | Depends | Status |
|---|---|---|---|---|
| S3-01 | This design + discovery package | Orchestrator | — | ✅ DONE (this deliverable) |
| S3-02 | Bridge leg: `/api/outputs`, `/api/task/:id/outputs`, `/api/events` (filtered global feed) + contract-probe extension | Orchestrator | S3-01 | NOT STARTED |
| S3-03 | App leg — outputs: adapter mapping, related outputs, Desktop copy, capability flip after bridge verification, tests | App team | S3-02 live + verified | NOT STARTED |
| S3-04 | Notifications feed: adapter polling + cursor, feed UI + badge, five-class mapping, tests | App team + Orchestrator | S3-02 | NOT STARTED |
| S3-05 | Web Push enhancement | — | D-06 decision | GATED — not started, not assumed |

Sequencing follows the proven Phase 2 pattern: bridge leg first, verified
live; app legs after; capability flags last. The outputs flags stay off
until S3-02 verifies, exactly as the Phase 2 write flags did.
