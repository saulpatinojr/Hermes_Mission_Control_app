# 01 — Executive Assessment

**Project Hermes · December 2026**

## Current condition: AMBER — sound foundations, concentrated risks

Project Hermes is not a stalled project; it is a nearly-finished Phase 1 sitting on top of several un-sequenced hardening tasks. Everything the system was supposed to prove has been proved at least once, and the assessment re-verified most of it live. What was missing was not invention — it was source control for one component, startup automation for the local services, automated testing, and an end-to-end validation of the app against the real system. Most of that has since landed (see the backlog, deliverable 05).

## What is working (verified)

- **Local inference.** Two locally served models answer on the agent host: a mid-size model as the daily driver (the larger served context, ~131k tokens) and a larger model (~65k served context) for bounded deep work. Both serve real agent workloads at interactive speeds.
- **Both agent teams.** The content team's four profiles (strategist, writer, editor, social) completed a full kanban pipeline run end-to-end. The Hermes Architect Team's 11 profiles are installed from the Agent Packs catalog, credential-free by design (verified: every Architect profile's environment file is comment-only), and its smoke task completed. The dual-model routing policy (deliverable 14) governs which work goes to which model.
- **The bridge path.** Verified route by route: public health check, 401 for anonymous board access, 200 with the authentication header, over loopback and over the private-network HTTPS route. The joined session — the real app, in Desktop mode, showing the live board — has also been exercised end-to-end, and Phase 1 is accepted (deliverable 10).
- **The Mission Control app.** Live and serving as an installable PWA. The DesktopAdapter's source does what the architecture requires: read-only, header-only authentication, honest LIVE/CACHED/OFFLINE states, publishing impossible by construction. The adapter has a unit-test suite, and CI runs tests, typecheck, and build on every change.
- **Integrations.** Content drafting runs through a capability-scoped agent API whose keys have no publish or delete path for any agent, by design. External-domain integrations follow a one-sanctioned-path-per-domain rule (see deliverable 12 for the reference investigation).

## What is incomplete

1. **Duplicate dispatch is understood as an event, not yet as a mechanism.** A duplicate decomposition incident is documented; the root-cause analysis is assigned to the Architect Team and no safeguard exists yet.
2. **Service startup is not fully automated.** The model servers start at sign-in; the remaining local services (gateway, bridge, dashboard) do not yet all return automatically after a restart. This is a tracked hardening item, not an unknown.
3. **Request Detail and Agents data.** The board view is complete; the richer detail views (execution history, comments, per-agent activity) are designed (deliverable 11) but not yet built.
4. **Bridge credential hardening.** The per-device token model is designed; implementation is a gated security-boundary decision (register item D-02).

## Why progress appeared stalled

The remaining work was never a missing capability — it was a set of small, individually small items (an in-app validation, a startup change, a code sync, a plugin verdict) that each waited on a separate decision or moment, with nothing sequencing them. The delivery process fixes that: they are now a backlog with owners, a critical path, and sprints.

## What prevents completion

Phase 1 acceptance is complete. The open items are the gated and deferred ones in the decision register: the bridge credential model (D-02) before Phase 2 adds write controls, repository settings (D-04), and the second-environment preparation review that gates Phase 4 (D-05). Two requirements have no implementation path yet and are tracked openly rather than dropped: a verified execution-cancellation mechanism (R-14) and a cloud adapter (R-18), both Phase 2+ discovery items.

## Bottom line

The system exists and demonstrably works: local models, two agent teams, a verified bridge contract, and a read-only Mission Control accepted for Phase 1. The current sprint turns "works" into "recovers by itself, is reproducible from this repository, and is guarded by tests."
