# 09 — Sprint 1 Plan (First Execution Sprint)

**Project Hermes · Sprint 0 · Directive §18-I · December 8, 2026**

Sprint 1 = Stabilization (directive §17). All work below is inside existing authorization: the directive's §6 priorities, PLAN.md's Level 1/Level 2 scope, and Saul's continuous-operation instruction. Nothing here starts a phase, changes a security boundary, or touches the desktop. Workforce: Koda, Replit Agent, Hermes Architect Team — **no Claude Code** (removed by Saul, Dec 8).

## Assignments

| Task | Agent | Why this agent | Expected verification evidence |
|---|---|---|---|
| S1-01 Bridge source sync + README | **Koda** | Holds both sides (Surface file + repo push route) | SHA-256 of repo `bridge/bridge.py` == Surface original; README route/auth/CORS inventory matches Track C §10 line for line |
| S1-05a Bridge contract tests | **Koda** | Owns the bridge contract from Sprint 0 | Suite output: all assertions green against the live bridge; a deliberately broken check demonstrated to fail |
| S1-02 Reboot-proofing | **Koda** | Surface task management is Koda's established route | Trigger inspection for all five services + a controlled cold-start verification per service; full-stack probe green |
| S1-03 Duplicate-dispatch safeguard | **Architect Team** (RCA, card `t_2b91a00a`, python-distinguished-engineer) → **Koda** (implementation) | First real Arch assignment; Python depth sits in that profile | RCA writeup on the Surface; replay test on a scratch tenant yields exactly one graph |
| S1-04 Bridge security hardening design | **Koda** | Design only — implementation gated by D-02 | Design doc in repo `docs/`; Saul-readable in one pass |
| S1-05b Adapter unit tests (Vitest) | **Replit Agent** | App code lives in the Replit workspace; repo stays source of truth via its git link | `pnpm test` green in `app/`; cases cover the Track A §5 behaviors; commit on `main` |
| S1-05c CI typecheck/build workflow | **Replit Agent** | Only route that can land workflow files (Koda's connector cannot) | Workflow visible in Actions, green on push + PR |
| S1-06 HA plugin tools investigation | **Koda** | Log/config forensics on the Surface | Written root cause (or precise residual unknown) on the issue; Saul's V-02 test script prepared verbatim |
| S1-07 Discovery write-back + ADRs | **Koda** | Documentation is orchestration work | Repo diff: discovery report updated, 4 ADRs filed, decision register corrected |
| S1-08 Repo hygiene pack | **Koda** | Mechanical doc work | Placeholder grep = 0 in touched files (SECURITY.md contact line waits on D-04 wording) |
| S1-09 Manifest reconciliation | **Koda** | Owns the deploy scripts | Verify-mode re-run: manifest counts == on-disk counts, both fields |
| S1-10 Desktop-mode data design | **Architect Team** (follow-on card, python-distinguished-engineer) | kanban.db schema study is local, read-only, Python-fluent work | Design doc: DB capabilities/limits + endpoint sketches, filed to the repo via Koda |

## Sequencing

- **Immediately (parallel):** S1-01, S1-02, S1-06, S1-03 (already running via the gateway dispatcher).
- **On S1-01:** S1-05a, S1-04, S1-07.
- **Replit track (parallel, independent):** S1-05b → S1-05c.
- **As capacity allows:** S1-08, S1-09, S1-10.
- **Critical path watch:** S1-01 → S1-05a is the spine of the Phase 1 path (deliverable 06); it is worked first every session until green.

## Reporting cadence (per Saul's continuous-operation instruction)

- Progress reports to Saul as items verify — each report answers directive §15's six questions (what changed, what was verified, what remains, what is blocked, what happens next, what decisions are required).
- Escalation only at true 0% advancement (the Decision Register is the complete list of such items as of Sprint 0).
- Sprint 1 closes with the S2-01 acceptance pack assembled and waiting for Saul's V-01 validation and D-03 decision — not with a request for more instructions.

## Definition of done for Sprint 1

Every task's acceptance criteria met **with the verification evidence named above attached to its GitHub issue**, or the task is honestly reclassified (PARTIALLY IMPLEMENTED / BLOCKED) with the blocker in the register. Agent-reported completion without evidence does not close a task (directive §10).
