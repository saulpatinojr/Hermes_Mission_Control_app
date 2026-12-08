# 10 — Phase 1 Acceptance Pack (S2-01)

**Project Hermes · Sprint 2 · Backlog S2-01 · December 2026**

Assembled from fresh evidence. Phase 1 acceptance decision **D-03 was given by the project owner on Dec 8, 2026** (sign-off provided to lift the Phase 2 gate). This pack is the formal evidence record behind that sign-off; it does not reopen the decision. Rows that lack evidence are marked UNVERIFIED explicitly — nothing here is rounded up.

## Evidence summary

| # | Evidence | Result | When / how |
|---|---|---|---|
| E-1 | **V-01 in-app Desktop-mode test (project owner, mobile device)** | **VERIFIED** — the live board was viewed inside Mission Control in Desktop mode, over the private-network HTTPS bridge endpoint, with the token entered in the app's token field; bridge logs confirm no auth failures after correct entry | Dec 8, 2026, reported by the project owner |
| E-2 | **Bridge contract probe (S1-05a)** | **GREEN** — 9/9 assertions, 6/6 groups: health public 200 + counts; board anon 401; board with token 200 + tasks/status_order; preflight 204 + CORS headers; dispatch anon 401; unknown path with token 404 | Fresh run at pack assembly, against the running bridge (exit 0) |
| E-3 | **Local service stack** | All five services answer on the host: both model endpoints respond (root is POST-only; the 415 response is the healthy one), bridge → 401 on its authenticated root, dashboard → 200, visual office → 200. Bridge `/api/health`: ok=true with live board counts | Fresh on-host HTTP check at pack assembly |
| E-4 | **Bridge source control (S1-01)** | Repo `bridge/bridge.py` SHA-256 verified byte-identical to the running original; commit `222ee8e` on main | Dec 8, 2026 (Sprint 1) |
| E-5 | **Offline / cache behavior** | **UNVERIFIED in-app.** LIVE/CACHED/OFFLINE state logic is verified in the DesktopAdapter source and covered by unit tests; the in-app offline demonstration was not part of the V-01 session | Carried as an exception (below) |
| E-6 | **PWA install check (V-03)** | **UNVERIFIED.** Manifest/service-worker/shell verified in source; Add-to-Home-Screen standalone launch on a device has not been confirmed | Carried as an exception (below) |

## Phase 1 criteria → evidence (RTM rows)

| Req | Criterion | Status after this pack | Evidence |
|---|---|---|---|
| R-04 | Mission Control shows real Hermes data via DesktopAdapter | **VERIFIED WORKING** | E-1, E-2, E-4 |
| R-05 | Board visibility: real tasks, statuses, assignees | **VERIFIED WORKING** | E-1 (live board in-app), E-2 (board payload), E-3 (health counts) |
| R-08 | Connection management: saved connection, Demo/Desktop switching | **VERIFIED WORKING** (Desktop path exercised end-to-end) | E-1; source verification stands for the switching logic |
| R-09 | Honest states: LIVE / CACHED / OFFLINE distinguished | **IMPLEMENTED BUT UNVERIFIED** for the offline leg; LIVE leg verified | E-1 (LIVE), E-5 (offline UNVERIFIED) |
| R-10 | PWA installable, standalone, mobile-first | **IMPLEMENTED BUT UNVERIFIED** | E-6 |
| R-06 | Request Detail (comments/history/outputs) | PARTIALLY IMPLEMENTED — not a Phase 1 acceptance blocker per the approved scoping; design is S1-10, build is S2-02 | RTM deliverable 02 |
| R-07 | Agents screen from real profile data | PARTIALLY IMPLEMENTED — same scoping as R-06 | RTM deliverable 02 |

## Exceptions carried past acceptance (named, per the D-03 "accept with exceptions" pattern)

1. **R-09 offline leg** — in-app CACHED/OFFLINE demonstration still owed; a two-minute check the project owner can run in the same sitting as V-03.
2. **V-03 / R-10** — PWA install + standalone launch unconfirmed on-device.
3. **S1-02 startup automation** — the startup fix is still pending and controlled-restart verification is DEFERRED by the project owner ("not urgent"). The stack is up (E-3), but a restart still requires manual service starts for the gateway, bridge, and dashboard.

## What this unlocks

- D-03 is recorded as **DECIDED — Phase 1 accepted** in the decision register (deliverable 08, updated with this pack).
- Per the sign-off, the Phase 2 gate is lifted: Phase 2 design and supported-API verification (S2-04) may begin as soon as Sprint 1 closes. Phase 2 *scope* decisions that cross the autonomy gates (security boundary D-02, write controls) still require the project owner's approval — acceptance of Phase 1 does not pre-approve them.
