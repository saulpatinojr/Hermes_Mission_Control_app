# Project Hermes — Delivery Documents

**Project Hermes · December 2026**

Project Hermes has two products: the **Hermes Architect Team** — a team of specialist AI agent profiles, installed from the Agent Packs catalog and served by local models — and **Hermes Mission Control**, a progressive web app that gives the project owner a live, honest window into the agent ecosystem. These documents record the products' requirements, architecture, design decisions, and delivery status at product level.

## Contents

| # | Document |
|---|---|
| 01 | [Executive Assessment](01-executive-assessment.md) |
| 02 | [Requirements Traceability Matrix](02-requirements-traceability-matrix.md) |
| 03 | [Architecture Assessment](03-architecture-assessment.md) |
| 04 | [Technical Gap Analysis](04-technical-gap-analysis.md) |
| 05 | [Recovery Backlog](05-recovery-backlog.md) |
| 06 | [Critical Path to Phase 1 Acceptance](06-critical-path.md) |
| 07 | [125% Improvement Proposals](07-125-improvement-proposals.md) |
| 08 | [Decision Register](08-decision-register.md) |
| 09 | [Sprint 1 Plan](09-sprint-1-plan.md) |
| 10 | [Phase 1 Acceptance Pack](10-phase-1-acceptance-pack.md) |
| 11 | [Desktop-Mode Data Design](11-desktop-mode-data-design.md) |
| 12 | [Smart-Home Plugin Findings](12-s1-06-ha-plugin-findings.md) |
| 13 | [Manifest Reconciliation](13-s1-09-manifest-reconciliation.md) |
| 14 | [Dual-Model Reliability Policy](14-s1-11-dual-model-policy.md) |
| 15 | [Phase 2 Design Package](15-s2-04-phase-2-design.md) |
| 16 | [R-14 Worker-Stop Discovery Spike](16-r14-worker-stop-spike.md) |
| 18 | [Phase 3 Design Package: Outputs & Notifications](18-phase-3-design.md) |
| 19 | [Phase 4 Design Package: Multiple Environments](19-phase-4-design-package.md) |
| 20 | [Phase 5 Evaluation Package: Native, Wrapped, or PWA Continuation](20-phase-5-native-evaluation.md) |

## Project health: AMBER

Verified progress with material risks. The foundations are proven: local inference serving two agent teams, the bridge path between the app and the agent host, the published app, an adapter test suite, and CI. Phase 1 (read-only Mission Control) is accepted. Phase 2 (operational controls) is complete: the bridge write controls are deployed and live-verified, and the full Desktop control set is enabled in the app. Phase 3 (outputs & notifications) has started: its design package (deliverable 18) is complete, with the bridge leg as the next build. The remaining risks are concentrated and known: a local duplicate-decomposition safeguard is implemented with the upstream fix tracked separately, and service startup automation is a tracked hardening item.

## Headline facts

- Local inference: two locally served models (a mid-size default model and a larger bounded-task model) power all agent work; no cloud inference is required for the core workflows.
- The Hermes Architect Team: 11 specialist profiles installed from the Agent Packs catalog, holding no credentials by design; a separate 4-profile content team runs on the same kanban system.
- Mission Control connects to the agent host through a small bridge service with a verified contract (public health check, authenticated board reads, one sanctioned write path); the app is read-only by construction in Phase 1.
- The app carries an automated adapter test suite, and CI runs install, tests, typecheck, and build on every push and pull request.
