# 07 — 125% Improvement Proposals

**Project Hermes · December 2026**

These are **not** baseline requirements. They are proposals beyond the approved scope, per the project's instruction to think outside the box and surface valuable ideas rather than hold them in. Each names the measurable gain against one of the six 125% dimensions (Functional completeness, Reliability, User Experience, Observability, Security, Maintainability). Implementation happens only inside the autonomy gates: analysis and design freely; anything touching security boundaries, architecture, or a new phase goes to the project owner first.

## P-01 — Bridge contract test as a standing gate, not a one-off suite
**Dimension: Reliability / Maintainability.** S1-05a built the contract probe for Sprint 1. The 125% step: wire the same probe to run (a) after every bridge restart on the host and (b) against the repo copy in CI, so "the bridge in GitHub" and "the bridge the app talks to" can never silently diverge again — the exact failure mode the assessment found. *Measure:* contract drift detected in minutes, not at the next audit. *Cost:* small; reuses S1-05a.

## P-02 — A stack supervisor with a real health model
**Dimension: Reliability / Observability.** Replace the per-service scheduled tasks with one at-sign-in supervisor that starts the services in dependency order (models → gateway → bridge/dashboard/visual office), staggers the two model servers (directly addressing G-O3's co-load stall), and maintains a health file implementing the architecture's failure taxonomy (host offline vs bridge down vs gateway stopped vs agent blocked). Extend `/api/health` to serve per-service states, so Mission Control can show *which* layer is down instead of a bare OFFLINE. *Measure:* post-restart full-stack recovery with zero manual steps; health states match the taxonomy vocabulary. *Cost:* medium; subsumes S1-02 if the project owner prefers it over trigger patches.

## P-03 — Idempotency as a product feature, not just a bug fix
**Dimension: Reliability / Functional completeness.** The duplicate-dispatch RCA will design the decompose safeguard. The 125% step: extend the same thinking to the bridge's dispatch endpoint — accept an `Idempotency-Key` header and dedupe within a window, mirroring the kanban CLI's own idempotency-key semantics — so Phase 2's controls inherit a duplicate-safe write path from day one. *Measure:* replayed dispatch requests produce exactly one execution. *Cost:* small once the RCA lands.

## P-04 — "Changed since you last looked" for cached mode
**Dimension: User Experience.** When the app falls back to its cached board, it already knows the cache timestamp. Show the delta on reconnect — "3 tasks completed while you were offline" — computed from the fresh board against the cache. It turns the honest OFFLINE state from a dead end into information, and it makes the LIVE/CACHED distinction *felt* rather than merely labeled. *Measure:* cached sessions end with a comprehensible delta, zero extra endpoints (the data is already in both payloads). *Cost:* small, app-side only.

## P-05 — A living project status page in the repo
**Dimension: Observability.** The delivery model asks for continuous visibility. Maintain `docs/delivery/status.md` in the repo — health (GREEN/AMBER/RED), verified completion per RTM row, active sprint items, blockers, pending validations — regenerated at every sprint report. The project owner gets the project's state by opening one page, on any device, without asking. *Measure:* status page never more than one working session stale. *Cost:* small; it is a by-product of reporting that already happens.

## P-06 — Model routing policy for the two local models
**Dimension: Reliability / Functional completeness.** Observed co-load failures and restart latency showed the two model servers sharing one memory pool are not free. A documented routing policy — the larger model for bounded design/review work, the default model for quick and long-running tasks, staggered starts, a per-server context budget — converts folklore into configuration the teams actually follow. *Measure:* zero GPU-memory-class failures across Sprint 1–2 workloads; restart-to-ready back near solo timings. *Cost:* small; mostly profile config + documentation. *(Adopted: deliverable 14.)*

## P-07 — Give the Agents screen a real heartbeat
**Dimension: Observability / User Experience.** S1-10 designs `/api/agents` from profile data. The 125% step: include each profile's *last activity* (most recent card touched, from the kanban store) and current assignment, so the Agents screen answers the question that motivated Mission Control — "who is doing what, right now" — eliminating invisible agent work. *Measure:* every profile shows a truthful state (working / idle since … / blocked). *Cost:* folded into S1-10/S2-02.

## P-08 — Pre-flight for every future phase: a "verified API inventory"
**Dimension: Maintainability / Functional completeness.** Phase 2's biggest risk is building on assumed Hermes capabilities (cancellation already has no verified mechanism). Maintain a living inventory — every Hermes CLI/API surface the project depends on, with its verification date and evidence — seeded from the assessment's findings (kanban create flags incl. idempotency keys, dispatch behavior, dashboard API shape). Each phase's design then starts from facts. *Measure:* zero features designed against unverified endpoints (the architecture's guardrail #1, made mechanical). *Cost:* small; grows by accretion.

## Explicitly not proposed

- **A cloud back end or public exposure** — violates the local-first requirement and the architecture's non-goals.
- **Auto-merging or auto-publishing anything** — outside the autonomy gates, permanently.
- **Rebuilding the bridge in another stack** — preserve what works; the stdlib bridge is adequate and now understood.
