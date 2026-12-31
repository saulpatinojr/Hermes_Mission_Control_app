# 21 — Living Verified-API Inventory

**Project Hermes · Updated December 10, 2026**

This implements P-08 from deliverable 07. Every future design starts here:
a surface may be designed against only at the classification recorded below.
`VERIFIED` means the named behavior was exercised at the stated level;
documentation or schema alone is labeled as such. Absence is recorded
explicitly so a missing verb is never reinvented as an assumed endpoint.
Detailed evidence remains in deliverables 05, 11, and 15–20.

## Hermes kanban mechanisms

| Surface | Classification | Evidence / constraint |
|---|---|---|
| Dispatch pass | VERIFIED WORKING | Live bridge contract probes, Phase 0/1 onward |
| Create with idempotency key | VERIFIED WORKING | Phase 2 live verification: replay returns the original task, no duplicate |
| Comment | VERIFIED WORKING | Phase 2 bridge control, live-verified |
| Block (Hold) / unblock | VERIFIED WORKING | Phase 2; retry is unblock plus dispatch, not a separate verb |
| Assign / archive (Withdraw) | VERIFIED WORKING | Phase 2 bridge controls, live-verified |
| Reclaim | VERIFIED WORKING | R-14 work: stops and requeues; alone it is not a durable Stop |
| Composite Stop | VERIFIED WORKING | Reclaim-then-block as one server-side sequence, confirmed at process level with no respawn in the observation window |
| Approval | VERIFIED as a pattern only | No approve verb exists: `review-required:` block, reviewer comment, then unblock |
| Answer a task in `review` | DOCUMENTED, NOT YET EXERCISED LIVE | `complete` finishes it, `reopen-review` returns it to its agent (Hermes kanban documentation, read December 31, 2026); the bridge offers both as `approve` and `send-back` |
| Native cancel | UNSUPPORTED | No native cancel verb; honest labels are Stop, Hold, and Withdraw |
| Bridge complete | NOT STARTED / not exposed | Operator completion exists in the kanban surface, but the bridge exposes no complete verb and clients keep it off |
| Atomic duplicate-decomposition claim | PARTIAL | Local safeguard replay-verified; atomic claim and uniqueness remain upstream |

## Mission Control bridge reads

All except health are token-authenticated; anonymous rejection and unknown-id
behavior were included in contract verification where applicable.

| Surface | Classification | Evidence |
|---|---|---|
| `GET /api/health` incl. environment identity | VERIFIED WORKING | S4-02 live read-back; identity absent when unconfigured |
| `GET /api/board` | VERIFIED WORKING | Phase 1 contract and acceptance evidence |
| `GET /api/task/:id`, `/runs`, `/events`, `/comments` | VERIFIED WORKING | S2-02 authenticated live probes; event limit/cursor honored |
| `GET /api/agents` | VERIFIED WORKING | S2-02 live probe returned real agents |
| `GET /api/events` (board-level) | VERIFIED WORKING | S3-02 live and fixture probes; S3-04 acceptance replay |
| `GET /api/outputs`, `GET /api/task/:id/outputs` | VERIFIED WORKING | S3-02; honest empty attachments and per-item availability |
| Output content route | VERIFIED WORKING | Store-record-driven resolution, root confinement, denylist and caps; missing recorded file 410, cross-task id 404, out-of-roots refusal |

## Notifications and push

| Surface | Classification | Evidence / constraint |
|---|---|---|
| Worthy-class derivation | VERIFIED WORKING | S3-04 replay: completed, blocked, approval-required, terminal failed; crashed is feed-only; heartbeat/lifecycle noise excluded |
| `GET /api/push/key`, `GET /api/push/status` | VERIFIED WORKING | S3-05 live verification; public key only |
| `POST /api/push/subscribe` / `unsubscribe` | VERIFIED WORKING at contract level | Fixture round-trip drained to zero; owner device permission still pending |
| Web Push closed-app delivery | IMPLEMENTED BUT UNVERIFIED | Sender and app legs verified without a real owner-device delivery |
| Native APNs push | NOT STARTED | Explicitly outside S5-06; needs D-07 credential/security decision |
| Output approval | UNSUPPORTED | No output-approval source exists; clients keep approve off |

## Client contracts

- Web: environment registry, migration, per-environment caches/cursors,
  identity handshake, mismatch forcing writes off, and read-only posture for
  unverified entries are repo/CI-verified (S4-03); owner device replay is
  IMPLEMENTED BUT UNVERIFIED.
- Native universal iOS/iPadOS and visionOS: read path, write controls,
  request detail, outputs, and in-app notifications are VERIFIED WORKING in
  CI on the 27 SDKs; both signed apps uploaded to TestFlight. On-device
  installs and use remain IMPLEMENTED BUT UNVERIFIED.
- Demo data is never evidence for a live surface.

## Known unknowns and gates

- Smart-home plugin tools: platform connection verified, tool grant not
  established; owner in-app V-02 test pending (deliverable 12).
- A second real environment: fixture-level isolation verified; real second
  environment remains behind D-05.
- Phase 6 visual office in Mission Control: NOT STARTED and phase-gated; no
  embedding or control surface should be assumed.
- Standing contract gate after every restart and in CI (P-01): not yet
  implemented as proposed, so this inventory's dates must be refreshed by
  explicit probes, not inferred from service uptime.

## Update rule

When a surface changes classification, update this page in the same delivery
cycle with the evidence level and date. Downgrade on contrary evidence;
never carry a classification forward from a summary alone.
