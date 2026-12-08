# 04 — Technical Gap Analysis

**Project Hermes · December 2026**

The difference between (A) the intended product, (B) the implemented product, (C) the verified product, and (D) the product required for final acceptance — ranked by severity, impact, technical risk, dependencies, effort, and priority. Requirement references point at the RTM (deliverable 02). Status notes reflect the position after Sprint 1.

## Functional gaps

| ID | Gap | A vs B/C | Severity | Impact | Risk | Effort | Priority | Status |
|---|---|---|---|---|---|---|---|---|
| G-F1 | The DesktopAdapter had never run end-to-end inside the real app; Phase 1's acceptance evidence did not exist | A=verified live data in-app; B=implemented; C=components only | High | Blocked Phase 1 acceptance | Low (path proven piecewise) | Trivial | P0 | **Resolved** — end-to-end in-app session verified; Phase 1 accepted (deliverable 10) |
| G-F2 | Request Detail in Desktop mode has no comments, execution history, or outputs — the adapter returns empty lists by construction and the bridge serves no such endpoints | A=full detail; B=board fields only | High | A Phase 1 screen is hollow against real data | Medium | Medium | P1 | Open — data design done (deliverable 11); build is backlog S2-02 |
| G-F3 | Agents screen is inferred from board assignees; roles, models, skills, and availability are not available to the app | A=real agent info; B=inference | Medium | The teams are not visible as teams | Low | Medium (new bridge endpoint) | P1 | Open — design in deliverable 11 |
| G-F4 | PWA installability, standalone behavior, and offline handling unverified on a device | A=installable PWA; B=code present | Medium | Mobile usability is a Phase 1 criterion | Low | Trivial (device check) | P1 | Open — carried as an acceptance exception |
| G-F5 | Demo disclosure is a sentence in the page, not a persistent banner; after in-app navigation the "sample data" nature may not stay visible | A=clearly labeled at all times | Low | Trust/labeling risk | Low | Small (app change) | P2 | Open — backlog S2-03 |

## Architectural gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority | Status |
|---|---|---|---|---|---|---|---|
| G-A1 | The working bridge implementation was **not in source control** — the repo `bridge/` held only a README; the code existed solely on the agent host (R-27) | Critical | Loss of the host = loss of Phase 0; no review, no history, no reproducibility | High | Small (mechanical sync + docs) | P0 | **Resolved** — implementation in repo, hash-verified (backlog S1-01) |
| G-A2 | Adapter contracts described in `shared/contracts/` (README) but implemented in `app/src/lib/hermes-types.ts` — two homes, drift risk as write ops arrive | Medium | Phase 2 contract confusion | Medium | Small–Medium | P1 | Open |
| G-A3 | No ADRs recorded despite real decisions: bridge path sanctioned, public health contract, on-device token storage, PWA-first | Medium | Decisions get re-litigated or lost | Medium | Small | P1 | **Resolved** — ADRs 0001–0004 filed |
| G-A4 | Bridge couples the Phase 0 status page to the API service; dead duplicate `/api/health` branch in the bridge code | Low | Maintenance confusion; page shares fate with API | Low | Small | P2 | Open — page fate is part of decision D-02 |
| G-A5 | Repo carries `artifacts/api-server` + `lib/db` whose architectural role was undocumented | Low | Unclear what is product vs template residue | Low | Small (document or prune) | P2 | **Resolved** — roles documented in `replit.md` (kept as template residue) |

## Operational gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority | Status |
|---|---|---|---|---|---|---|---|
| G-O1 | Service startup is not fully automated: gateway, bridge, and dashboard do not yet all start at sign-in; only the model servers do (R-26) | High | A restart can silently take Mission Control and the dispatcher down until services are started manually | High (certain to recur) | Small | P0 | Open — backlog S1-02, deferred by the project owner |
| G-O2 | Duplicate dispatch/decomposition has no safeguard; a duplicate-decomposition incident produced duplicate external side effects (two identical content drafts) (R-25) | High | Duplicate work and duplicate external artifacts | Medium | Medium (RCA in progress) | P0 | Open — RCA in progress; safeguard follows (backlog S1-03) |
| G-O3 | Dual-model memory pressure: the two local model servers share one unified-memory pool; co-residency stretches restart times, and a large prompt under co-load has caused a server failure. No start staggering or routing policy existed | Medium | Reliability of the whole ecosystem under real load | Medium | Small–Medium (policy + staggering) | P1 | **Addressed** — routing/context policy written (deliverable 14); config enforcement pending |
| G-O4 | No health monitoring or failure alerting: service failures are found by people or by audit, not by the system. Bridge health is pull-only | Medium | Silent outages between checks | Medium | Medium | P1 | Open — proposal P-02 |
| G-O5 | Arch-team manifest counted pack skills only; every profile also carries a uniform set of shared skills — audits kept flagging false drift (R-23 note) | Low | Noise in verification | Low | Small | P2 | **Resolved** — manifest v2 reconciles exactly (deliverable 13) |

## Security gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority | Status |
|---|---|---|---|---|---|---|---|
| G-S1 | Single shared bridge token, and query-string auth accepted (query form takes precedence over the header). Tokens in URLs leak into browser history and any URL logging (R-28) | High | One leak compromises the only gate | Medium | Medium (per-device tokens; header-only for the API) | P1 (design P0; implementation gated by D-02) | Design done; implementation gated |
| G-S2 | Bridge token stored in browser storage (script-readable). Currently an unrecorded implicit acceptance | Medium | Token theft if the app ever loads hostile content | Low–Medium | Small to record; Medium to change | P1 | Recorded (ADR 0003); change is part of D-02 |
| G-S3 | `main` branch is unprotected — direct pushes land without review (the app workspace pushes directly) | Medium | Unreviewed code reaches the live app on republish | Medium | Small (repo settings) | P1 | Open — register item D-04 |
| G-S4 | Code scanning analyzes GitHub Actions only — the TypeScript app is not scanned | Medium | Blind spot over the entire codebase | Medium | Trivial (one config line, via an authorized route) | P1 | Open — register item D-01 |
| G-S5 | Public `/api/health` discloses live board counts to anyone on the private network | Low | Minor information disclosure, deliberate contract | Low | Small (document as ADR) | P2 | **Resolved** — recorded as ADR 0002 |
| G-S6 | SECURITY.md is incomplete (supported-versions and maintainer-contact content missing) | Low | Reporting path unclear | Low | Small | P2 | Open — waits on register item D-04 wording |

## Development gaps

| ID | Gap | Severity | Impact | Risk | Effort | Priority | Status |
|---|---|---|---|---|---|---|---|
| G-D1 | Zero automated tests at every level — no files, framework, scripts, or CI (R-33) | High | Every change is verified by hand or not at all; regressions ship silently | High | Medium (initial suites) | P0 | **Resolved for the initial suites** — bridge contract probe + app adapter unit tests exist and pass; broader coverage remains future work |
| G-D2 | No CI runs build/typecheck on push/PR | Medium | Breakage discovered late | Medium | Small (workflow via the app-workspace git route) | P1 | **Resolved** — CI workflow on `main`, runs verified successful |
| G-D3 | `replit.md` was still the unfilled template; README had no run/deploy commands | Medium | Reproducibility and onboarding debt | Low | Small | P2 | **Resolved** — `replit.md` filled in full |
| G-D4 | Template leftovers unresolved: `overlays/`, `scripts/`, `docs/TEMPLATE.md`, `labels.json`; labels/Discussions state not verifiable via the connector | Low | Repo hygiene; template checklist possibly open | Low | Small | P2 | Partially resolved — keep/prune decisions recorded; labels/Discussions sit in D-04 |
| G-D5 | The app workspace can carry unpublished publish-marker commits; history reading must account for them | Low | Audit noise | Low | None (documented here) | P3 | Noted |

## The A/B/C/D summary

- **(A) Intended:** a verified, read-only Mission Control over a self-recovering local ecosystem, reproducible from GitHub, on a tested codebase.
- **(B) Implemented:** all of the read path, both agent teams, the integrations — plus (initially) an unversioned bridge and an untested codebase.
- **(C) Verified:** everything in B, including the in-app Desktop session; PWA behavior on device and the smart-home plugin's tools remain unverified.
- **(D) Required for Phase 1 acceptance:** C + the in-app validation + bridge in source control + contract tests — all met; Phase 1 is accepted with two named exceptions (the offline-state leg and the PWA install check), carried in deliverable 10.
