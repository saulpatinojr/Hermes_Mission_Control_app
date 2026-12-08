# 09 — Sprint 1 Plan (First Execution Sprint)

**Project Hermes · December 2026**

Sprint 1 = Stabilization. All work below is inside existing authorization: the directive's priorities, the plan's Level 1/Level 2 scope, and the project's continuous-operation instruction. Nothing here starts a phase, changes a security boundary, or touches the second environment. Workforce: Orchestrator, App team (app workspace), Hermes Architect Team.

## Assignments

| Task | Agent | Why this agent | Expected verification evidence |
|---|---|---|---|
| S1-01 Bridge source sync + README | **Orchestrator** | Holds both sides (running file + repo push route) | SHA-256 of repo `bridge/bridge.py` == running original; README route/auth/CORS inventory matches the verified contract line for line |
| S1-05a Bridge contract tests | **Orchestrator** | Owns the bridge contract from the assessment | Suite output: all assertions green against the running bridge; a deliberately broken check demonstrated to fail |
| S1-02 Service startup automation | **Orchestrator** | Host task management is the orchestrator's established route | Startup inspection for all five services + a controlled cold-start verification per service; full-stack probe green |
| S1-03 Duplicate-dispatch safeguard | **Architect Team** (RCA, python-distinguished-engineer) → **Orchestrator** (implementation) | First real Architect assignment; Python depth sits in that profile | RCA write-up filed with the team; replay test on a scratch tenant yields exactly one graph |
| S1-04 Bridge security hardening design | **Orchestrator** | Design only — implementation gated by D-02 | Design doc in repo `docs/`; owner-readable in one pass |
| S1-05b Adapter unit tests | **App team** | App code lives in the app workspace; repo stays source of truth via its git link | `pnpm test` green in `app/`; cases cover the verified adapter behaviors; commit on `main` |
| S1-05c CI test/typecheck/build workflow | **App team** | Only route that can land workflow files (the automation's connector cannot) | Workflow visible in Actions, green on push + PR |
| S1-06 Smart-home plugin tools investigation | **Orchestrator** | Log/config forensics on the host | Written root cause (or precise residual unknown) on the issue; the in-app confirmation test prepared verbatim |
| S1-07 Discovery write-back + ADRs | **Orchestrator** | Documentation is orchestration work | Repo diff: discovery report updated, 4 ADRs filed, decision register corrected |
| S1-08 Repo hygiene pack | **Orchestrator** | Mechanical doc work | Placeholder grep = 0 in touched files (SECURITY.md contact line waits on D-04 wording) |
| S1-09 Manifest reconciliation | **Orchestrator** | Owns the deploy scripts | Verify-mode re-run: manifest counts == on-disk counts, both fields |
| S1-10 Desktop-mode data design | **Architect Team** (follow-on assignment, python-distinguished-engineer) or Orchestrator fallback | Kanban-store schema study is local, read-only, Python-fluent work | Design doc: store capabilities/limits + endpoint sketches, filed to the repo via the Orchestrator |

## Sequencing

- **Immediately (parallel):** S1-01, S1-02, S1-06, S1-03 (via the gateway dispatcher).
- **On S1-01:** S1-05a, S1-04, S1-07.
- **App track (parallel, independent):** S1-05b → S1-05c.
- **As capacity allows:** S1-08, S1-09, S1-10.
- **Critical path watch:** S1-01 → S1-05a is the spine of the Phase 1 path (deliverable 06); it is worked first every session until green.

## Reporting cadence (per the continuous-operation instruction)

- Progress reports to the project owner as items verify — each report answers the standing six questions (what changed, what was verified, what remains, what is blocked, what happens next, what decisions are required).
- Escalation only at true 0% advancement (the Decision Register is the complete list of such items).
- Sprint 1 closes with the S2-01 acceptance pack assembled — not with a request for more instructions.

## Definition of done for Sprint 1

Every task's acceptance criteria met **with the verification evidence named above attached to its GitHub issue**, or the task is honestly reclassified (PARTIALLY IMPLEMENTED / BLOCKED) with the blocker in the register. Agent-reported completion without evidence does not close a task.
