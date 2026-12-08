# 0004. Mission Control is PWA-first; native is a later, gated evaluation

- **Status:** Accepted
- **Date:** 2026-12-08
- **Owners:** Delivery lead (Koda), project owner (approver)
- **Issue:** #21 (S1-07)

## Context

The project's governing documents set the order: PWA first, native iOS deferred
to Phase 5, the Pixel Office screen to Phase 6. The app was built in
Replit as a Vite/React PWA against adapter contracts (`shared/contracts/`)
with a labeled MockAdapter for Demo mode and a DesktopAdapter for the
live bridge. Phase 1 was accepted on this basis (D-03, 2026-12-08).

## Decision

Mission Control remains a PWA through Phases 1–4. All capability work
targets the adapter contracts so a future native shell can reuse them.
Native iOS is evaluated only at the Phase 5 gate, on evidence the PWA
cannot meet a requirement (e.g. keychain storage, push notifications
beyond PWA limits) — not on preference alone.

## Alternatives considered

| Alternative | Benefits | Drawbacks | Reason not selected |
| --- | --- | --- | --- |
| Native iOS now | Keychain, full push, app-store presence | New toolchain and review cycle before any Phase 1 value; contradicts the governing docs | Deferred to Phase 5 by the project roadmap |
| Desktop-only web app (no PWA install) | Simplest hosting | Loses the phone home-screen use case that is the product's point | Rejected — the phone is the primary surface (V-01 was a phone test) |

## Consequences

- PWA install verification (V-03) remains an open validation in the
  Phase 1 acceptance pack, honestly marked UNVERIFIED.
- Adapter-first design is a standing constraint on app work (S1-05b
  tests target the adapter behaviors).
- Demo/Desktop mode separation (MockAdapter vs DesktopAdapter) is the
  mechanism that keeps the PWA demonstrable without a live bridge.

## Validation

Owner: Koda. Evidence: Phase 1 acceptance pack
(`docs/delivery/10-phase-1-acceptance-pack.md`); app live at its Replit
deployment with Demo and Desktop modes.

## Rollback or revisit trigger

The Phase 5 gate, or a verified PWA platform limitation blocking a
roadmap requirement, reopens this decision.
