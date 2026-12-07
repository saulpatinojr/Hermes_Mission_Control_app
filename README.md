# Hermes Mission Control

A universal mobile companion for Hermes agent environments — Desktop, Cloud, and
self-hosted — built to eliminate invisible agent work: every request, agent,
execution, and output visible and manageable from one interface.

**Status:** Phase 0 (Connectivity Proof) in progress. Development happens in
Replit; this repository is the source of truth.

## Documents

- `docs/hermes-universal-architecture.md` — the governing architecture (v0.3)
- `docs/hermes-technical-discovery.md` — the Phase -1 discovery checklist
- `docs/discovery-report.md` — discovery findings from the live Surface deployment

## Layout

- `app/` — the PWA (Replit workspace)
- `bridge/` — the independently deployable bridge service
- `shared/contracts/` — the adapter contracts every deployment implements
- `docs/` — architecture, discovery, and decision records

## Ground rules (from the architecture)

- Verify APIs before implementing. Never invent endpoints.
- Mock data only when clearly labeled.
- Publishing is disabled.
- One approved phase at a time.
