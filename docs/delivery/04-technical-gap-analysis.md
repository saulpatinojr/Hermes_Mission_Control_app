# 04 — Technical Gap Analysis

**Project Hermes · Sprint 0 · Directive §18-D · December 8, 2026**

The difference between (A) the intended product, (B) the implemented product, (C) the verified product, and (D) the product required for final acceptance — ranked per directive §5 by severity, impact, technical risk, dependencies, effort, and priority. Requirement references point at the RTM (deliverable 02).

## Functional gaps

| ID | Gap | A vs B/C | Severity | Impact | Risk | Effort | Priority |
|---|---|---|---|---|---|---|---|
| G-F1 | The DesktopAdapter has never run end-to-end inside the real app; Phase 1's acceptance evidence does not exist | A=verified live data in-app; B=implemented; C=components only | High | Blocks Phase 1 acceptance | Low (path proven piecewise) | Trivial (Saul, ~2 min) | P0 |
| G-F2 | Request Detail in Desktop mode has no comments, execution history, or outputs — the adapter returns empty lists by construction and the bridge serves no such endpoints | A=full detail; B=board fields only | High | A Phase 1 screen is hollow against real data | Medium (depends on what kanban.db stores — unexamined) | Medium | P1 |
| G-F3 | Agents screen is inferred from board assignees; roles, models, skills, and availability are not available to the app | A=real agent info; B=inference | Medium | Saul cannot see his teams as teams | Low | Medium (new bridge endpoint) | P1 |
| G-F4 | PWA installability, standalone behavior, and offline handling unverified on a device | A=installable PWA; B=code present | Medium | Mobile usability is a Phase 1 criterion | Low | Trivial (device check) | P1 |
| G-F5 | Demo disclosure is a sentence in the page, not a persistent banner; after in-app navigation the "sample data" nature may not stay visible | A=clearly labeled at all times | Low | Trust/labeling risk | Low | Small (Replit change) | P2 |

## Architectural gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority |
|---|---|---|---|---|---|---|
| G-A1 | The working bridge implementation is **not in source control** — repo `bridge/` holds only a README; the code exists solely on the Surface (R-27) | Critical | Loss of the Surface = loss of Phase 0; no review, no history, no reproducibility | High | Small (mechanical sync + docs) | P0 |
| G-A2 | Adapter contracts described in `shared/contracts/` (README) but implemented in `app/src/lib/hermes-types.ts` — two homes, drift risk as write ops arrive | Medium | Phase 2 contract confusion | Medium | Small–Medium | P1 |
| G-A3 | No ADRs recorded (`docs/adr/` is scaffolding) despite real decisions: bridge path sanctioned, public health contract, on-device token storage, PWA-first | Medium | Decisions get re-litigated or lost | Medium | Small | P1 |
| G-A4 | Bridge couples the Phase 0 spike page to the API service; dead duplicate `/api/health` branch in bridge.py | Low | Maintenance confusion; page shares fate with API | Low | Small | P2 |
| G-A5 | Repo carries `artifacts/api-server` + `lib/db` whose architectural role is undocumented | Low | Unclear what is product vs template residue | Low | Small (document or prune) | P2 |

## Operational gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority |
|---|---|---|---|---|---|---|
| G-O1 | Reboot recovery is incomplete: gateway, bridge, dashboard run on one-time past triggers; only the model servers are AtLogOn. The dashboard process already outlived its task once (R-26) | High | Any reboot silently takes Mission Control and the dispatcher down — Saul experienced this Dec 7 | High (certain to recur) | Small | P0 |
| G-O2 | Duplicate dispatch/decomposition has no safeguard; the Dec 7 incident produced duplicate external side effects (two identical HCW drafts) (R-25) | High | Duplicate work and duplicate external artifacts | Medium | Medium (RCA in flight) | P0 |
| G-O3 | Dual-model memory pressure: the :8080 server crashed Dec 8 (CUDA illegal memory access, 47k-token prompt); co-loading the 80B stretched a 35B restart to ~5 minutes vs ~55s solo. No start staggering or routing policy exists | Medium | Reliability of the whole ecosystem under real load | Medium | Small–Medium (policy + staggering) | P1 |
| G-O4 | No health monitoring or failure alerting: service failures are found by Saul or by audit, not by the system. Bridge health is pull-only | Medium | Silent outages between checks | Medium | Medium | P1 |
| G-O5 | Arch-team manifest counts pack skills only; every profile actually carries +12 shared skills — audits will keep flagging false drift (R-23 note) | Low | Noise in verification | Low | Small | P2 |

## Security gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority |
|---|---|---|---|---|---|---|
| G-S1 | Single shared bridge token, and query-string auth accepted (`?token=` takes precedence over the header). Tokens in URLs leak into browser history and any URL logging (R-28) | High | One leak compromises the only gate | Medium | Medium (per-device tokens; header-only for the API) | P1 (design P0; implementation gated by D-02) |
| G-S2 | Bridge token stored in browser localStorage (XSS-readable). Currently an unrecorded implicit acceptance | Medium | Token theft if the app ever loads hostile content | Low–Medium | Small to record; Medium to change | P1 |
| G-S3 | `main` branch is unprotected — direct pushes land without review (the Replit workspace pushes directly) | Medium | Unreviewed code reaches the live app on republish | Medium | Small (Saul, repo settings) | P1 |
| G-S4 | CodeQL analyzes `actions` only — the TypeScript app is not scanned | Medium | Blind spot over the entire codebase | Medium | Trivial for Saul (one line); blocked for Koda (no Workflows permission) | P1 |
| G-S5 | Public `/api/health` discloses live board counts to anyone on the tailnet | Low | Minor information disclosure, deliberate contract | Low | Small (document as ADR) | P2 |
| G-S6 | SECURITY.md still contains template placeholder rows and an unfilled maintainer-contact section | Low | Reporting path unclear | Low | Small | P2 |

## Development gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority |
|---|---|---|---|---|---|---|
| G-D1 | Zero automated tests at every level — no files, framework, scripts, or CI (R-33; directive §14 unimplemented) | High | Every change is verified by hand or not at all; regressions ship silently | High | Medium (initial suites) | P0 |
| G-D2 | No CI runs build/typecheck on push/PR | Medium | Breakage discovered late | Medium | Small (workflow via Replit-git route) | P1 |
| G-D3 | `replit.md` is still the unfilled template; README has no run/deploy commands | Medium | Reproducibility and onboarding debt | Low | Small | P2 |
| G-D4 | Template leftovers unresolved: `overlays/`, `scripts/`, `docs/TEMPLATE.md`, `labels.json`; labels/Discussions state not verifiable via the connector | Low | Repo hygiene; TEMPLATE checklist possibly open | Low | Small | P2 |
| G-D5 | Replit workspace carries an unpublished empty publish-marker commit; history reading must know to ignore it | Low | Audit noise | Low | None (documented here) | P3 |

## The A/B/C/D summary

- **(A) Intended:** a verified, read-only Mission Control over a self-recovering local ecosystem, reproducible from GitHub, on a tested codebase.
- **(B) Implemented:** all of the read path, both agent teams, the integrations — plus an unversioned bridge and an untested codebase.
- **(C) Verified:** everything in B except the in-app Desktop session, PWA behavior on device, and the HA plugin's tools.
- **(D) Required for Phase 1 acceptance:** C + Saul's in-app validation + bridge in source control + contract tests + reboot recovery — i.e., Sprint 1 plus one two-minute action of Saul's. Nothing in D requires new invention.
