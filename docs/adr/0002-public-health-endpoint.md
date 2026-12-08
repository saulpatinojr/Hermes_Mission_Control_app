# 0002. `GET /api/health` is a public endpoint

- **Status:** Accepted
- **Date:** 2026-12-08
- **Owners:** Delivery lead (Koda), project owner (approver)
- **Issue:** #21 (S1-07)

## Context

Every bridge route requires the shared token — except `/api/health`,
which was made public during Phase 0 so the app (and any connectivity
check) can distinguish "bridge unreachable" from "token wrong" without
holding a credential. The endpoint returns `{"ok": true, "service":
"mission-control-bridge", "counts": {<status>: n}}` — status counts only,
computed live from the board. It exposes no task titles, assignees, or
content. The bridge itself is reachable only on loopback and the tailnet
(Tailscale Serve), never on the public internet.

## Decision

`/api/health` remains public (no token) as a permanent part of the bridge
contract, with a strict content limit: liveness plus per-status counts.
Any change that would add titles, ids, timestamps of individual tasks, or
other board content to this route requires a new ADR and the project
owner's approval.

## Alternatives considered

| Alternative | Benefits | Drawbacks | Reason not selected |
| --- | --- | --- | --- |
| Require the token on health too | Smallest possible surface | App cannot tell "offline" from "unauthorized" before token entry; the V-01 phone test depended on this distinction | Worse failure diagnosis for zero content gain — counts are not sensitive at this exposure level |
| Separate unauthenticated ping on a different port | Keeps one auth rule per listener | Second listener to run, bind, and document | Complexity without benefit |

## Consequences

- The S1-05a contract probe asserts health is public (200, no token) —
  contract drift here fails the suite loudly, by design.
- The app's LIVE/CACHED/OFFLINE state machine can probe connectivity
  before any token is configured.
- Exposure is bounded by the tailnet: a future change that publishes the
  bridge beyond the tailnet reopens this ADR automatically.

## Validation

Owner: Koda. Evidence: contract probe groups 1 (health public 200) green
against the live bridge, 2026-12-08; behavior documented in
`bridge/README.md`.

## Rollback or revisit trigger

Any proposal to expose the bridge outside the tailnet, or to enrich the
health payload beyond counts, reopens this decision.
