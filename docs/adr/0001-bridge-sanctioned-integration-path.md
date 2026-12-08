# 0001. The bridge is the sanctioned Desktop integration path

- **Status:** Accepted
- **Date:** 2026-12-08
- **Owners:** Delivery lead (Koda), project owner (approver)
- **Issue:** #21 (S1-07)

## Context

Mission Control needs board data from Hermes on the host machine. The
discovery report (v0.1, 2026-12-07) left the bridge↔Hermes surface open:
the dashboard REST API is protected by an ephemeral session token whose
lifecycle for external clients is undocumented, and the governing
architecture (§5.1) forbids relying on undocumented internal APIs without
an explicit architectural decision. Phase 0 was built and verified in the
meantime: a single-file Python bridge that reads `kanban.db` through a
SQLite read-only URI and writes only by invoking the supported
`hermes kanban dispatch` CLI.

## Decision

The bridge, as implemented in `bridge/` and documented in
`bridge/README.md`, is the sanctioned integration path between Mission
Control and Hermes Desktop:

- **Reads:** direct SQLite access to `kanban.db` via a read-only URI
  (`mode=ro`). The bridge never writes to the database.
- **Writes:** only through the supported Hermes CLI (`hermes kanban
  dispatch` today). Any future write must likewise go through a supported
  CLI verb or a documented API — never a database write and never the
  dashboard's ephemeral session token.
- The bridge binds loopback + the host's tailnet IP only; phone access is
  exclusively via Tailscale Serve.

## Alternatives considered

| Alternative | Benefits | Drawbacks | Reason not selected |
| --- | --- | --- | --- |
| Dashboard REST API with its session token | Live views, documented routes | Token lifecycle for external clients undocumented; bridge would hold a credential meant for first-party UI sessions | Violates architecture §5.1 without this decision; the token question never resolved cleanly |
| CLI for reads as well as writes | Fully supported surface | Process spawn per poll; poorer fit for a 5-second-refresh board | Reads via read-only SQLite are safer (cannot mutate) and cheaper; CLI retained for writes |
| Direct DB writes for full control | Simple | Unsupported, risks corrupting agent state, bypasses dispatcher invariants | Rejected outright |

## Consequences

- Phase 1 shipped and was accepted (D-03, 2026-12-08) on this path.
- The bridge is a maintained component: its source lives in this repo
  (S1-01), its contract is probe-tested (S1-05a), and its auth hardening is
  designed in `docs/bridge-security-hardening-design.md` (S1-04, gated by
  D-02).
- If Nous ships a documented external API for Desktop, this ADR should be
  revisited and the bridge retired in its favor.

## Validation

Owner: Koda. Evidence: bridge live since Phase 0; contract probe green
9/9 assertions against the live bridge (S1-05a, 2026-12-08); V-01 in-app
verification by the project owner (2026-12-08).

## Rollback or revisit trigger

A documented Nous API for external clients, or a Hermes upgrade that
changes the `kanban.db` schema incompatibly, reopens this decision.
