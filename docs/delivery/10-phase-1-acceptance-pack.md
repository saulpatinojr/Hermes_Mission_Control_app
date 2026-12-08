# 10 — Phase 1 Acceptance Pack (S2-01)

**Project Hermes · Sprint 2 · Backlog S2-01 / GitHub issue #25 · December 8, 2026**

Assembled by Koda from fresh evidence. Phase 1 acceptance decision **D-03 was
given by Saul on Dec 8, 2026 ~2:00 AM CT** ("i want to provide sign off of
phase 1 to avoid the gate for phase 2"). This pack is the formal evidence
record behind that sign-off; it does not reopen the decision. Rows that lack
evidence are marked UNVERIFIED explicitly — nothing here is rounded up.

## Evidence summary

| # | Evidence | Result | When / how |
|---|---|---|---|
| E-1 | **V-01 in-app Desktop-mode test (Saul, iPhone)** | **VERIFIED** — Saul viewed the live board inside Mission Control in Desktop mode (HTTPS bridge URL `https://ltsurulta.taila0f99b.ts.net`, token entered in the token field); bridge log confirms no auth failures after correct entry | Dec 8, 2026 ~1:58 AM CT, reported by Saul; recorded in PLAN.md |
| E-2 | **Bridge contract probe (S1-05a)** | **GREEN** — 9/9 assertions, 6/6 groups: health public 200 + counts; board anon 401; board with token 200 + tasks/status_order; preflight 204 + CORS headers; dispatch anon 401; unknown path with token 404 | Fresh run this cycle, Dec 8, 2026 ~2:10 AM CT, `bridge/contract_probe.py` against the live Surface bridge (exit 0) |
| E-3 | **Surface service stack** | All five services answer on-machine: llama :8080 → 415, llama :8081 → 415 (root is POST-only; 415 is the healthy response), bridge :8791 → 401 (spike page auth), dashboard :9119 → 200, Pixel Office :8113 → 200. Bridge `/api/health`: ok=true, counts done 13 / todo 2 / running 1 / ready 1 / blocked 1 | Fresh check this cycle, Dec 8, 2026 ~2:05 AM CT, on-machine HTTP via SSH |
| E-4 | **Bridge source control (S1-01)** | Repo `bridge/bridge.py` SHA-256 verified byte-identical to the Surface original; commit `222ee8e` on main | Dec 8, 2026 (Sprint 1) |
| E-5 | **Offline / cache behavior** | **UNVERIFIED in-app.** LIVE/CACHED/OFFLINE state logic is verified in the DesktopAdapter source (Sprint 0, Track A §5); the in-app offline toggle test was not part of Saul's V-01 session | Carried as an exception (below) |
| E-6 | **PWA install check (V-03)** | **UNVERIFIED.** Manifest/service-worker/shell verified in source (commit `33c7941`); Add-to-Home-Screen standalone launch on Saul's iPhone has not been confirmed | Carried as an exception (below) |

## Phase 1 criteria → evidence (RTM rows)

| Req | Criterion | Status after this pack | Evidence |
|---|---|---|---|
| R-04 | Mission Control shows real Hermes data via DesktopAdapter | **VERIFIED WORKING** | E-1, E-2, E-4 |
| R-05 | Board visibility: real tasks, statuses, assignees | **VERIFIED WORKING** | E-1 (live board in-app), E-2 (board payload), E-3 (health counts) |
| R-08 | Connection management: saved connection, Demo/Desktop switching | **VERIFIED WORKING** (Desktop path exercised end-to-end by Saul) | E-1; source verification from Sprint 0 stands for the switching logic |
| R-09 | Honest states: LIVE / CACHED / OFFLINE distinguished | **IMPLEMENTED BUT UNVERIFIED** for the offline leg; LIVE leg verified | E-1 (LIVE), E-5 (offline UNVERIFIED) |
| R-10 | PWA installable, standalone, mobile-first | **IMPLEMENTED BUT UNVERIFIED** | E-6 |
| R-06 | Request Detail (comments/history/outputs) | PARTIALLY IMPLEMENTED — not a Phase 1 acceptance blocker per Sprint 0 scoping; design is S1-10, build is S2-02 | RTM deliverable 02 |
| R-07 | Agents screen from real profile data | PARTIALLY IMPLEMENTED — same scoping as R-06 | RTM deliverable 02 |

## Exceptions carried past acceptance (named, per D-03 "accept with exceptions" pattern)

1. **R-09 offline leg** — in-app CACHED/OFFLINE demonstration still owed; a
   two-minute check Saul can run in the same sitting as V-03.
2. **V-03 / R-10** — PWA install + standalone launch unconfirmed on-device.
3. **S1-02 reboot-proofing** — trigger fix still pending; controlled-reboot
   verification DEFERRED by Saul (Dec 8, 2026 ~1:49 AM, "not urgent"). The
   stack is up now (E-3) but a reboot still requires manual service starts
   for gateway/bridge/dashboard.

## What this unlocks

- D-03 is recorded as **DECIDED — Phase 1 accepted** in the decision
  register (deliverable 08, updated with this pack).
- Per Saul's sign-off instruction, the Phase 2 gate is lifted: Phase 2
  design and supported-API verification (S2-04) may begin as soon as
  Sprint 1 closes. Phase 2 *scope* decisions that cross the autonomy gates
  (security boundary D-02, write controls) still require Saul's approval —
  acceptance of Phase 1 does not pre-approve them.
