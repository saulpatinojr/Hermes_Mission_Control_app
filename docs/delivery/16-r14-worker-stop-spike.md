# 16 — R-14 Worker-Stop Discovery Spike (S2-04 follow-up)

**Project Hermes · Sprint 2 · December 2026**
**Status: SPIKE COMPLETE — findings verified live on the installed build.**
**Scope discipline:** every test ran on a scratch tenant with the local
default model and workspaces under a scratch folder that was removed
afterward. No production board, task, service, gateway, or configuration
was touched. Spawning was done by the gateway's own dispatcher tick.

Test workload per task: append enumerated lines to an output file in the
task's workspace, a few lines per append, toward a large target line
count — long-running and harmless. Four tasks were created, one per
mechanism tested. All four are archived; the scratch folder is deleted.

## Verdict summary

| Mechanism | Board-state effect | Worker-process effect | Verdict |
|---|---|---|---|
| `block` on a running task | Run closes at once, outcome `blocked`; task `blocked`; no respawn | **Session kept executing 22+ min** until its host process was killed manually | **PARTIAL** — Hold, not Stop |
| `archive` on a running task | Status `archived` at once; terminal; never respawned | Worker was still in its first turn and showed no later activity; but the block case proves a flowing session is not guaranteed to stop | **PARTIAL** — Withdraw, not Stop |
| `reclaim` on a running task | Task `running → ready` at once; run closes, outcome `reclaimed`; dispatcher respawns within ~60 s | Original worker process gone; original session silent after reclaim | **VERIFIED WORKING** — as stop-and-requeue |
| Kill worker PID (from the run record) | Run closes as `crashed` within ~5 s with a clear error; crash-retry respawns the task in ~30 s | Process dies immediately (verified) | **VERIFIED WORKING** — as a worker stop; not a task stop by itself |

**Headline:** no single kanban verb is a true Stop for a running worker.
Board state and worker processes can diverge (see the zombie finding).
A Stop control the UI can honestly label needs a composition plus
process-level confirmation.

## (a) Block on a running task — PARTIAL

- The block closed the run immediately — run status/outcome `blocked`,
  summary = the block reason; the task read `blocked` at every
  subsequent poll; no respawn.
- **But the agent session did not stop.** The session created new
  output in its workspace after the block, was still making model API
  calls more than 20 minutes later, and kept writing for minutes after
  the task was archived during spike cleanup.
- A dispatch pass even reported the task's workers as reaped, and the
  run's recorded worker PID did die — yet the session's actual host
  process (identified as the process holding the established connection
  to the model server) survived. The session only went quiet when that
  host process was killed manually.
- Conclusion: block is a reliable board-state hold (run closed, work
  resumable via unblock) and must never be presented as stopping a
  running worker.

## (b) Archive on a running task — PARTIAL

- Archive took effect immediately: status read `archived` at once and
  at repeated polls over the following minute; never respawned.
- Its session shows no agent activity after the initial turn — in this
  instance the worker did not continue. The evidence is thinner than
  (a) (the worker was still in its first turn), and (a) proves
  archive's sibling verb does not stop a flowing session, so archive is
  verified as Withdraw (terminal board state) and **unsupported as a
  worker stop**.

## (c) Reclaim + dispatcher stale-claim semantics — VERIFIED WORKING (stop-and-requeue)

- `reclaim` exists on this build; it was absent from the S2-04 design
  package's verb inventory.
- On a running task, reclaim returned success; the task went
  `running → ready` immediately; the run closed with outcome
  `reclaimed`; the original session showed no activity after reclaim;
  the original worker process was gone when checked minutes later.
- The gateway dispatcher respawned the task on its own tick: a new run
  with a new session began roughly a minute after the reclaim, and the
  task read `running` again. Reclaim is therefore *stop-and-requeue*,
  not stop-and-stay-stopped.
- While a worker is healthy, diagnostics return empty and a dry-run
  dispatch reports no reclaimed/crashed/timed-out/stale claims —
  stale-claim detection does not flag a live worker. Dispatch summaries
  expose the lifecycle counters plus a "reaped workers" line — which,
  per (a), can claim a reap that did not terminate the actual session
  host process.

## (d) Kill the worker PID — VERIFIED WORKING (worker stop; task auto-retries)

- The run record exposes a worker PID per run. Killing that process
  was confirmed at process level within seconds.
- The run closed as status/outcome `crashed` within ~5 s of the kill,
  with a clear "managed worker lost" error. This was the fastest,
  cleanest detection of any mechanism tested.
- The task itself did **not** stay stopped: crash-retry respawned it —
  a new run began its first turn ~30 s after the kill, so the task
  read `running` at every poll. (The dispatch documentation records
  the guard: auto-block after a per-task failure limit, default 2
  consecutive non-success attempts.)

## Cross-cutting finding — the zombie gap

Kanban state, run records, and OS processes are three different things
on this build:

1. A run can be closed (`blocked`) and its recorded worker PID dead
   while the agent session executes on in a sibling host process,
   writing to its workspace for tens of minutes.
2. The dispatcher's "reaped workers" report is therefore not proof of
   termination.
3. The only reliable termination evidence observed is process-level:
   the session's agent-log stream goes quiet and/or its connection to
   the model server drops.

Any Phase 2 Stop implementation must confirm at that level before
reporting success — the same read-back discipline the Phase 2 design
already requires for board state, extended to the worker process.

## What a verified Stop would have to be (design input, not built)

- **Stop a queued/ready task:** `block` — already verified; label Hold.
- **Withdraw any task:** `archive` — verified board-terminal; label Withdraw.
- **Stop a running worker and keep it stopped:** `reclaim` (or PID
  kill) to end the worker, **plus** `block`/`archive` to prevent the
  dispatcher's respawn/crash-retry — sequenced against a respawn that
  arrived in ~30–60 s in these tests, and followed by process-level
  confirmation (session log quiet / model connection dropped), because
  of the zombie gap. The exact sequencing (reclaim-then-block vs
  block-then-reclaim) is untested and is the natural follow-up spike;
  note block-first is known to leave the zombie, so reclaim-first is
  the promising order.
- R-14 stays **open**: no native cancel/stop verb exists; a composed
  Stop is plausible but unverified as a composition.

## Caveats

- One run per mechanism, one build, local-model latency: the default
  model's first turn took ~30–60 s, so (a) and (b) landed during the
  worker's first turn; file-growth evidence for (a) materialized
  afterward and is the strongest zombie evidence. Respawn latencies
  (~30–60 s) are gateway-tick dependent and will vary.
- Evidence (spike logs with full status/run/process traces) was
  captured during the run under the scratch spike folder and removed
  with it after extraction; this document is the durable record.
