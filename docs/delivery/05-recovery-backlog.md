# 05 — Recovery Backlog

**Project Hermes · Sprint 0 · Directive §18-E · December 8, 2026**

Organized per directive §17. Every task carries an owner, dependencies, priority, acceptance criteria, and a verification method (directive §10: DONE requires evidence). Owners: **Koda** (orchestration/direct work), **Replit** (Replit Agent, app code), **Arch** (Hermes Architect Team), **Saul** (validations and gated actions only). Sprint 1 items marked ★ are filed as GitHub issues in `saulpatinojr/Hermes_Mission_Control_app`.

## Sprint 0 — Assessment & Baseline (this sprint)

| ID | Task | Owner | Status |
|---|---|---|---|
| S0-01 | Verify current state across repo, Replit app, Surface environment (3 audit tracks) | Koda | DONE — evidence in deliverables 01–04 |
| S0-02 | Reconstruct requirements; build the RTM | Koda | DONE — deliverable 02 |
| S0-03 | Gap analysis, architecture assessment, critical path, 125% proposals, decision register | Koda | DONE — deliverables 03, 04, 06, 07, 08 |
| S0-04 | File the Sprint 1 backlog as GitHub issues | Koda | DONE with this deliverable set (issue numbers in the Sprint 0 report) |
| S0-05 | Issue the Architect Team's first assignment (duplicate-dispatch RCA) | Koda → Arch | DONE — card `t_2b91a00a`, tenant `arch` |

## Sprint 1 — Stabilization (directive §17)

| ID | Task | Owner | Depends | Pri | Acceptance criteria | Verification |
|---|---|---|---|---|---|---|
| S1-01 ★ ✅ DONE Dec 8 (commit `222ee8e`; launcher sanitized — see PLAN.md State) | **Bridge source control:** commit the Surface's working `bridge.py` + `run-bridge.ps1` to repo `bridge/`; rewrite `bridge/README.md` with endpoints, auth model, data contracts, deployment, configuration, recovery | Koda | — | P0 | Repo copy is byte-identical to the Surface original (hash match); README documents all four routes, both auth forms, CORS values, binds, and the restart procedure | Hash comparison + contract probe against the repo copy run locally |
| S1-02 ★ | **Reboot-proof the stack:** give KodaGateway, KodaBridge, KodaDashboard at-sign-in triggers (or fold into the stack-supervisor design, P-02); resolve the dashboard task/process divergence so the task owns the process | Koda | — | P0 | After a reboot + sign-in, all five services answer without manual steps | Controlled reboot test (scheduled with Saul's awareness) or trigger inspection + cold-start simulation per service |
| S1-03 ★ (RCA IN PROGRESS Dec 8: board re-checked ~02:40 CT — done 13 / todo 2 / running 2 / blocked 1; writeup file not yet present; `t_0fc465be` BLOCKED on qwen3-next-80b context-window failures; see issue #15 and S1-11) | **Duplicate-dispatch safeguards:** implement the RCA's recommended control (claim-before-decompose / idempotent decomposition) in the operating pattern and, if designed, in the bridge's dispatch path | Arch (RCA) → Koda | RCA card `t_2b91a00a` | P0 | Re-running the Dec-7 scenario (manual dispatch racing a tick) produces exactly one graph | Replay test on a scratch tenant; RCA writeup at `C:\Users\saulp\Hermes-Team\duplicate-dispatch-analysis.md` |
| S1-04 ★ ✅ DESIGN DONE Dec 8 (`docs/bridge-security-hardening-design.md` pushed; implementation gated by D-02) | **Bridge security hardening — design:** per-device token model, header-only auth for the API, fate of the spike page and of `?token=`, rotation procedure | Koda | S1-01 | P1 | Written design Saul can approve in one read; implementation estimate included | Design doc in repo `docs/`; implementation waits on decision D-02 (security boundary) |
| S1-05a ★ ✅ DONE Dec 8 (probe green vs live bridge, commit `222ee8e`) | **Bridge contract tests:** an automated probe suite asserting the live contract (health public 200; board anon 401; board auth 200; CORS preflight 204 + headers; dispatch auth required; 404 handling) | Koda | S1-01 | P0 | Suite runs green against the live bridge and fails loudly on contract drift | Test run output attached to the issue |
| S1-05b ★ | **App adapter unit tests:** introduce Vitest; cover `normalizeBaseUrl` rejections, board parsing/validation, LIVE/CACHED/OFFLINE transitions, capability hard-offs | Replit | — | P1 | `pnpm test` exists and passes in `app/`; adapter behaviors from Track A §5 each have a case | CI/local run output; test files in repo |
| S1-05c ★ | **CI for build/typecheck:** a workflow running typecheck + build on push/PR, landed via the Replit-workspace git route (Koda's connector cannot push workflow files) | Replit | S1-05b | P1 | Workflow runs on a PR and on push to `main` | Workflow run history in the repo |
| S1-06 ★ | **HA plugin tools investigation:** determine why `tools.override` reports "not granted" and no `ha_*` tools register, despite the platform adapter connecting; check the capability-grant mechanism in config/docs; prepare Saul's exact in-app test | Koda | — | P1 | Root cause identified with log/config evidence, or a precise statement of what only the in-app test can settle | Log excerpts + config findings written to the issue |
| S1-07 ★ ✅ DONE Dec 8 (discovery-report v0.2 addendum + ADRs 0001–0004 pushed) | **Discovery write-back + ADRs:** update `docs/discovery-report.md` with Sprint 0 verified findings and the Desktop compatibility-matrix column; file ADRs for (1) bridge as sanctioned integration path, (2) public `/api/health` contract, (3) on-device token storage for Phase 1, (4) PWA-first | Koda | S1-01 | P1 | Docs merged; ADR register no longer empty; architecture decision register updated from "Proposed" where practice has decided | Repo diff review |
| S1-08 ★ ◐ PARTIAL Dec 8 (replit.md filled + artifacts/lib-db roles + prune-or-keep notes pushed; SECURITY.md does not exist in the repo — creating it waits on D-04 contact wording) | **Repo hygiene pack:** fill `replit.md`; complete SECURITY.md (supported-versions table, maintainer contact per D-04); document the `artifacts/` + `lib/db` role; prune-or-keep note for `overlays/`, `scripts/`, TEMPLATE.md | Koda | D-04 (contact line only) | P2 | No template placeholder text remains in lived docs | Grep for placeholder markers returns zero in the touched files |
| S1-09 ★ | **Manifest reconciliation:** update the arch-team manifest/deploy scripts to record pack skills and total skills (incl. the +12 shared) as separate fields | Koda | — | P2 | Manifest v2 matches a fresh on-disk count exactly | Re-run deploy in verify mode; counts equal |
| S1-10 ★ | **Desktop-mode data completeness — design:** read-only study of kanban.db's schema (comments, runs, history — what actually exists) and a design for `/api/agents` + Request Detail data (feeds R-06/R-07) | Arch (python-distinguished-engineer) or Koda | S1-01 | P1 | Design states what the DB can support, what it cannot, and the endpoint sketches | Design doc in repo `docs/` |

## Sprint 2 — Phase 1 Completion (directive §17)

| ID | Task | Owner | Depends | Pri | Acceptance criteria | Verification |
|---|---|---|---|---|---|---|
| S2-01 ★ ✅ ASSEMBLED Dec 8 (deliverable 10; D-03 signed off by Saul Dec 8 ~2:00 AM CT — Phase 1 ACCEPTED with named exceptions: R-09 offline leg + V-03 UNVERIFIED, S1-02 deferred) | **Phase 1 acceptance pack:** assemble the evidence bundle — in-app Desktop-mode session results, offline/cache behavior, PWA install check, contract-test output — for Saul's acceptance decision | Koda | S1-01, S1-02, S1-05a; Saul's in-app test (D-03) | P0 | Every Phase 1 criterion in the RTM carries evidence or an explicit UNVERIFIED mark | This pack, reviewed by Saul |
| S2-02 | **Request Detail + Agents data build:** implement S1-10's design (bridge endpoints + adapter + screens) | Koda + Replit | S1-10, Phase 1 acceptance not required for build, only for phase credit | P1 | Real history/agents render in Desktop mode | In-app verification (Saul) + adapter tests |
| S2-03 | **Demo-label hardening:** persistent demo banner while MockAdapter is active | Replit | — | P2 | Banner visible on every screen in Demo mode; absent in Desktop mode | Device check with S2-01 |
| S2-04 | **Phase 2 design package:** verified-API inventory for dispatch/retry/approval controls + the cancellation discovery (R-14), ready for Saul's phase-gate decision | Koda + Arch | Phase 1 acceptance | P1 | Design names only verified mechanisms; unknowns marked | Saul's phase approval (separate gate) |

## Later phases (tracked, not scheduled — phase gates apply)

- **Phase 2** Operational Controls → **Phase 3** Outputs & Notifications → **Phase 4** Multiple Environments (desktop rebuild stays behind its own backup-review gate, D-05) → **Phase 5** Native Evaluation → **Phase 6** Pixel Office screen. No phase starts without Saul's explicit approval (directive §12).
