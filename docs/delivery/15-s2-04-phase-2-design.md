# 15 — Phase 2 Design Package (S2-04)

**Project Hermes · Sprint 2 · December 2026**
**Status: DESIGN — no Phase 2 control is implemented by this document.**
**Gate note:** Phase 1 is accepted and the Phase 2 gate is lifted for
design and supported-API verification. Write controls that cross the
credential-model decision (D-02) still require that decision first.

## Purpose

Phase 2 adds operational controls to Mission Control: submit/dispatch,
retry, approval workflows, and agent controls (R-13), with execution
cancellation treated as a distinct operation (R-14). This package names
only mechanisms verified against the Hermes kanban surface; anything not
verified is marked UNKNOWN or UNSUPPORTED, never assumed.

## Verified mechanism inventory

Evidence classes: **live** = exercised against the running system;
**docs** = present in the official Hermes kanban reference for the
installed product line; **schema** = present in the kanban store study
(deliverable 11).

| Control | Mechanism | Evidence | Verdict |
|---|---|---|---|
| Dispatch (nudge) | Bridge `POST /api/dispatch` → `hermes kanban dispatch` (one-shot pass: reclaim stale claims, promote ready, claim, spawn) | live (bridge contract probe, Phase 0/1) + docs | VERIFIED WORKING |
| Submit a request | `hermes kanban create "<title>" --assignee <profile> [--tenant T] [--idempotency-key K]` | docs + store schema (`idempotency_key` column); create-with-key is the sanctioned dedup path | VERIFIED (docs/schema); bridge endpoint NOT STARTED |
| Comment / add context | `hermes kanban comment <id> "<text>"` — the durable annotation channel; a re-spawned worker reads the full thread | docs | VERIFIED (docs) |
| Retry a blocked/failed task | `hermes kanban unblock <id>` moves `blocked → ready`; the dispatcher re-spawns on its next tick. Dispatcher also auto-retries up to a per-task circuit breaker (`--max-retries`, default from config) and auto-blocks after the failure limit | docs | VERIFIED (docs) — retry is unblock + dispatch, not a separate verb |
| Pause / hold | `hermes kanban block <id> "<reason>"` | docs | VERIFIED (docs) |
| Reassign | `hermes kanban assign <id> <profile>` (`none` unassigns) | docs | VERIFIED (docs) |
| Complete / archive (operator-side) | `hermes kanban complete <id> --result "…"`, `hermes kanban archive <id>` | docs | VERIFIED (docs) — operator use only; workers complete their own tasks |
| Approval workflow | **No approve verb exists.** The documented human-in-the-loop pattern is: worker blocks with a reason prefixed `review-required:` and structured detail in a comment; the reviewer comments, then `unblock` re-spawns the worker with the thread — or comments changes and leaves it blocked | docs (worker lifecycle + pattern P5) | VERIFIED as a *pattern*; there is no dedicated approval API to call |
| Cancellation (R-14) | **No cancel verb exists** in the full CLI reference (verbs: list, show, create, assign, link, unlink, claim, comment, complete, block, unblock, archive, tail, dispatch, context, init, gc, watch, stats, runs, log, assignees, heartbeat, notify-*, specify, swarm, boards) | docs — exhaustive verb list checked | UNSUPPORTED as a distinct operation today |
| Worker stop (running task) | No verified mechanism stops an already-running worker process. `block` acts on task state, not on a live worker; stale-claim reclaim and crash reclaim are dispatcher-internal | docs | UNKNOWN — needs a dedicated discovery spike before any UI promises a Stop button |

## Cancellation discovery (R-14) — findings

1. There is no `cancel` verb and no cancelled status; the status set is
   `triage | todo | ready | running | blocked | done | archived`.
2. The honest Phase 2 substitutes, each labeled as what it is:
   - **Block** a queued/ready task — it will not dispatch while blocked;
     resumable via unblock. This is *hold*, not cancel.
   - **Archive** a task — terminal in normal flow, removes it from the
     active board. This is *withdraw*, not cancel.
   - A **running** worker cannot be verifiably stopped through the
     kanban surface today. Any "stop" UI would be a status edit, which
     R-14 explicitly forbids presenting as cancellation.
3. Recommendation: Phase 2 ships Hold (block) and Withdraw (archive)
   with those exact labels, and R-14 stays open as a discovery item
   until a worker-stop mechanism is verified on the installed build
   (candidate spike: dispatcher reclaim semantics + worker process
   lifecycle, tested on a scratch tenant).

## Proposed bridge surface (design only — implementation gated by D-02)

All endpoints behind the existing token auth, header form preferred;
all writes go through the supported CLI, never direct store writes
(ADR 0001). Request/response sketches:

- `POST /api/tasks` — body `{title, assignee, tenant?, idempotency_key}`
  → runs create; returns the task id. The idempotency key is mandatory
  for app-originated creates so a retried submission cannot duplicate
  a task (the S1-03 lesson applied at the API edge).
- `POST /api/tasks/:id/comment` — `{text, author}` → comment verb.
- `POST /api/tasks/:id/block` — `{reason}` → block verb (Hold).
- `POST /api/tasks/:id/unblock` — → unblock verb (Retry / approve-and-resume).
- `POST /api/tasks/:id/assign` — `{assignee}` → assign verb.
- `POST /api/tasks/:id/archive` — → archive verb (Withdraw).
- `POST /api/dispatch` — exists today; unchanged.
- No `/cancel` endpoint is proposed.

## App-side design

- Adapter capability flags for writes stay `false` until D-02 is
  decided and the bridge endpoints above are implemented and
  contract-tested; flipping a flag is a separate, evidenced step.
- Controls render only in Desktop (live) mode, never in Demo mode.
- Every control is confirm-first, and the result state is re-read from
  `/api/board` after the action — the app never paints an optimistic
  success the bridge did not return.
- Approval UX follows the verified pattern: a task blocked with a
  `review-required:` reason surfaces as "Awaiting review" with its
  comment thread; the reviewer's actions are *Comment* and
  *Approve & resume* (= unblock). No other approval semantics are implied.

## Sequencing

1. D-02 decision (credential model) — owner decision, blocks all write
   implementation.
2. S2-02 first (Request Detail + Agents reads, deliverable 11) — read
   controls land before write controls; detail view is where Phase 2
   controls attach.
3. Bridge write endpoints + contract-probe extension (new probe group
   per endpoint, incl. anon 401 and idempotent-create replay).
4. Adapter flags + UI, one control at a time, each verified in-app.
5. R-14 spike in parallel; its result decides whether a true Stop
   control ever joins the set.

## What this package does not do

- It does not start Phase 2 implementation, change any configuration,
  or alter the bridge's credential model.
- It does not promise cancellation, approvals-as-an-API, or agent
  start/stop controls — none are verified mechanisms today.
