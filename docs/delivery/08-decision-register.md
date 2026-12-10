# 08 — Decision Register

**Project Hermes · December 2026**

Per the project's operating rule, this register holds **only** items where advancement is truly 0% without the project owner. Everything else has been decided and documented in the backlog. Pending *validations* (not decisions) are listed at the end for completeness — work proceeds around them at IMPLEMENTED BUT UNVERIFIED.

## Decisions

### D-01 — Code-scanning coverage for the app code
- **Question:** The code-scanning workflow analyzes GitHub Actions only; the TypeScript app is unscanned. The automation's GitHub integration lacks Workflows permission, so it cannot push the fix. Who lands the one-line change (adding the `javascript-typescript` language)?
- **Recommendation:** The repo owner makes the edit in the GitHub web UI (~2 minutes) — or authorizes the alternate route: the change committed through the app workspace's git (the owner's own credentials), the same route used for the CI workflow (S1-05c).
- **Alternatives:** Leave it (a known blind spot over the whole codebase); fold it into a future app-workspace change without a separate decision.
- **Impact:** Security scanning coverage (G-S4). **Urgency:** Low–Medium — nothing blocking Sprint 1 is being missed today, but the gap should not survive Phase 2.

### D-02 — Bridge credential model (security boundary) — ✅ DECIDED (December 8, 2026)
- **Decision:** The project owner approved the bridge credential model: the bridge token moves out of the production launcher into the environment (fail-closed), and the single token — reachable only over the private network — gates both reads and the Phase 2 write controls. This also closes the S1-01 launcher deviation (the repo launcher's environment-variable model becomes the production model).
- **Impact:** S1-04 hardening implementation and deployment of the Phase 2 bridge write endpoints are unlocked, following the recorded deploy sequence: set the token as an environment variable on the host by an on-machine, value-blind copy; sync the verified bridge implementation and environment-based launcher to production with a dated backup; restart the bridge and re-probe; exercise each write endpoint once against a scratch tenant; then enable the app's capability flags one control at a time, each verified in-app by the project owner.
- **Note:** The approved model keeps a single token rather than the design's per-device table; per-device tokens remain a documented future hardening option in the S1-04 design, not a blocker for Phase 2.
- **Deployment:** The recorded sequence has been executed through the scratch-tenant exercise step and VERIFIED: the token is held in the environment (fail-closed), the verified bridge implementation and environment-based launcher are in production with dated backups, the bridge was restarted and re-probed healthy, and every write endpoint was exercised once against a scratch tenant (including an idempotent-create replay returning the original task). The composed Stop endpoint was subsequently deployed and live-verified the same way (a genuinely running scratch task stopped end to end: worker termination confirmed, the hold absorbed the requeue, no respawn across the observation window), completing the bridge-side Phase 2 control set (create/comment/block/unblock/assign/archive/stop). The repository's bridge source has been reconciled byte-identical to the deployed build. The final step — enabling the app capability flags — is COMPLETE: at the project owner's direction the remaining flags were enabled together, and the full Phase 2 Desktop control set is now on (create, comment, reassign, block, unblock, archive, and execution Stop). Capabilities with no underlying bridge verb stay off (`complete`, `cancel`); Phase 3 later enabled outputs list/preview, while output approval stays off because no output-approval source exists. The project owner's in-app verification of the full control set remains pending.

### D-03 — Phase 1 acceptance — ✅ DECIDED (December 8, 2026)
- **Decision:** The project owner signed off Phase 1 to avoid gating Phase 2. Phase 1 is **accepted**, with the named exceptions carried in the acceptance pack (deliverable 10): the R-09 offline leg and the V-03/R-10 PWA install check remain UNVERIFIED, and S1-02 startup automation stays deferred at the owner's word.
- **Impact:** The Phase 2 gate is LIFTED — Phase 2 design and supported-API verification (S2-04) may begin as soon as Sprint 1 closes. Phase 2 scope items that cross the autonomy gates (notably D-02, the bridge credential model, before any write controls) still require explicit approval; this sign-off does not pre-approve them.
- **Evidence:** Acceptance pack = deliverable 10 (S2-01), assembled with a fresh green contract probe and a fresh service-stack check.

### D-04 — Repository settings only the owner can set
- **Question:** (a) Enable branch protection on `main` (require a PR; add the CI checks now that S1-05c has landed)? (b) Create the labels from `.github/labels.json` and enable Discussions (the open TEMPLATE.md checklist)? (c) What contact + response target goes into SECURITY.md?
- **Recommendation:** Yes to protection (it also disciplines the app workspace's direct-push path); yes to labels; Discussions optional — the owner's call; SECURITY.md contact = the maintainer's preferred channel, in their words.
- **Impact:** Delivery-workflow integrity (R-34, G-S3) and repo hygiene (G-D4).
- **Urgency:** Low — none of it blocks Sprint 1 execution.

### D-05 — Second-environment preparation review (Phase 4 gate)
- **Question:** Has the project owner reviewed the second environment's pre-rebuild backup list and approved proceeding toward the rebuild — after the outstanding container-data check on that machine?
- **Recommendation:** Review when at that machine; the rebuild itself remains a separate, later go/no-go.
- **Impact:** The Phase 4 software is built and verified at test/fixture/CI level; this review gates adding a second real environment, not the registry or identity work already completed.
- **Urgency:** Low; it is the long pole for a second real environment.

### D-06 — Web Push for notifications — ✅ DECIDED (December 9, 2026)
- **Decision:** The project owner approved building Web Push.
- **Outcome:** The bridge subscription/key/status contract, separate sender, service-worker handlers, Settings flow, and adapter mapping are implemented and verified as recorded in S3-05. The private push key stays on the host.
- **Remaining validation:** The owner's on-device permission grant and a real notification arriving while the app is closed.

### D-07 — Native push credential and security model
- **Question:** Should the native apps add Apple Push Notification service delivery, and where should its credential and sender live?
- **Current state:** S5-06 explicitly shipped the native notifications feed in-app only. No APNs credential, device-token store, or sender has been created.
- **Impact:** Closed-app native notifications only; the in-app feed does not depend on it.
- **Urgency:** Low — decide after the TestFlight installs and in-app feed are verified on device.

## Validation gates (owner actions — not decisions; tracked here so they are never lost)

| ID | Validation | Unlocks | State |
|---|---|---|---|
| V-01 | Mission Control in-app Desktop-mode test (Settings → Desktop → bridge endpoint + token in its field; confirm LIVE, then offline behavior) | R-04/R-05/R-08/R-09 verification; D-03 | ✅ VERIFIED (Dec 8, 2026) — the live board was viewed in-app in Desktop mode; LIVE leg verified. The offline-behavior leg was not exercised and stays UNVERIFIED (acceptance-pack exception 1) |
| V-02 | Smart-home plugin test: ask the assistant **in the desktop app** to list devices via the plugin's tools | R-29 verdict (retire the interim path or keep digging) | Pending — the S1-06 diagnosis is complete meanwhile (deliverable 12) |
| V-03 | PWA install check on a phone (Add to Home Screen; standalone launch) | R-10 verification | Pending — can be done in the same sitting as the V-01 offline leg |
