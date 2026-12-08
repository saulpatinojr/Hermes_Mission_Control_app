# 01 — Executive Assessment

**Project Hermes · Sprint 0 · Directive §18-A · December 8, 2026**

## Current condition: AMBER — sound foundations, concentrated risks

Project Hermes is not a stalled project; it is a nearly-finished Phase 1 sitting on top of several un-sequenced hardening tasks. Everything the system was supposed to prove by now has been proved at least once, and Sprint 0 re-verified most of it live. What is missing is not invention — it is source control for one component, recovery behavior for three services, any automated testing at all, and one two-minute validation on Saul's phone.

## What is working (verified in Sprint 0, Dec 8, 2026)

- **Local inference.** Both llama.cpp servers answer on-machine: the 35B daily driver on :8080 (~66 tok/s in real workloads) and the 80B on :8081 (byte-verified model file, 48,410,988,384 bytes; real workloads at 52–57 tok/s). The 35B instance running now is the post-incident restart, with clean logs.
- **Both agent teams.** The HCW content team's four profiles completed 12/12 Kanban cards on Dec 7. The Hermes Architect Team's 11 profiles are installed from AgentPacks commit `367c3f14`, key-free by design (verified: every arch `.env` is comment-only), and its smoke card completed. Kanban stands at 13/13 done.
- **The Phase 0 bridge path.** Re-verified route by route: public health check, 401 for anonymous board access, 200 with the token header, over loopback, the tailnet IP, and the Tailscale Serve HTTPS route. This is the path Saul's iPhone used successfully on Dec 7.
- **The Mission Control app.** Deployment `4b295538` is live and serving; the repo is at `33c7941` with a clean history, zero open issues/PRs, and Dependabot proven (12/12 PRs merged Dec 7). The DesktopAdapter's source does what the architecture requires: read-only, header-only token, honest LIVE/CACHED/OFFLINE states, publishing impossible by construction.
- **Integrations.** HCW drafts work through a 5-capability agent key held only by the editor profile. The Home Assistant plugin's platform adapter is now **connected** (new evidence this sprint) — only its in-session tools remain unverified, and the proven custom skill remains the working path meanwhile.

## What is incomplete

1. **The bridge is not in source control.** The repo's `bridge/` folder holds only a README. The working implementation (CORS, public health contract, dispatch endpoint) exists solely on the Surface. If the Surface were lost, Phase 0 would have to be rebuilt from memory.
2. **The stack does not survive a reboot.** Only the two model servers start at sign-in. Gateway, bridge, and dashboard run on one-time triggers in the past; the dashboard's process has already outlived its scheduled task once. This is exactly the failure Saul experienced on Dec 7.
3. **Phase 1's last evidence is missing.** The DesktopAdapter has never been exercised end-to-end inside the real app. Every component on the path is verified; the joined session is not. Per Saul's rule it stands as IMPLEMENTED BUT UNVERIFIED, and work proceeds elsewhere.
4. **Zero automated tests.** No test files, no test framework, no test script, and no build CI anywhere in the repo. Directive §14 is entirely unimplemented; every regression so far has been caught by hand.
5. **Duplicate dispatch is understood as an event, not yet as a mechanism.** The Dec 7 double decomposition is documented; the root cause is now formally assigned to the Architect Team (card `t_2b91a00a`) and no safeguard exists yet.

## Why progress appeared stalled

The remaining work was never a missing capability — it was a set of small, individually-offered items (an in-app test, a startup-trigger change, a code sync, a plugin verdict) that each waited on a separate decision or a separate moment with Saul, while the scheduled watches that used to surface them were switched off when he cleared the board. Nothing was sequencing them. The directive fixes that: they are now a backlog with owners, a critical path, and a sprint.

## What prevents completion

Phase 1 acceptance has exactly one hard blocker: Saul's in-app Desktop-mode validation and sign-off (Decision Register D-03). Everything else on the critical path — bridge source sync, contract tests, reboot-proofing, the duplicate-dispatch safeguard — is executable now under the directive's Sprint 1 mandate and is planned in the Sprint 1 Plan (deliverable 09). The deeper constraints are structural and named honestly: Koda cannot push workflow files (the CodeQL TypeScript gap needs Saul's two-minute web edit or an authorized alternate route), and the desktop environment (Phase 4) stays gated behind Saul's backup-list review.

## Bottom line

The system Saul asked for exists and demonstrably works. Sprint 1 turns "works when started by hand" into "recovers by itself, is reproducible from GitHub, and is guarded by tests" — and puts Phase 1 acceptance in front of Saul with complete evidence.
