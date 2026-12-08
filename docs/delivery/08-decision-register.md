# 08 — Decision Register

**Project Hermes · December 2026**

Per the project's operating rule, this register holds **only** items where advancement is truly 0% without the project owner. Everything else has been decided and documented in the backlog. Pending *validations* (not decisions) are listed at the end for completeness — work proceeds around them at IMPLEMENTED BUT UNVERIFIED.

## Decisions

### D-01 — Code-scanning coverage for the app code
- **Question:** The code-scanning workflow analyzes GitHub Actions only; the TypeScript app is unscanned. The automation's GitHub integration lacks Workflows permission, so it cannot push the fix. Who lands the one-line change (adding the `javascript-typescript` language)?
- **Recommendation:** The repo owner makes the edit in the GitHub web UI (~2 minutes) — or authorizes the alternate route: the change committed through the app workspace's git (the owner's own credentials), the same route used for the CI workflow (S1-05c).
- **Alternatives:** Leave it (a known blind spot over the whole codebase); fold it into a future app-workspace change without a separate decision.
- **Impact:** Security scanning coverage (G-S4). **Urgency:** Low–Medium — nothing blocking Sprint 1 is being missed today, but the gap should not survive Phase 2.

### D-02 — Bridge credential model (security boundary)
- **Question:** Approve the target model the hardening design (S1-04) specifies: per-device tokens, header-only auth for the API (retire query-string auth), and the fate of the bridge's built-in status page (keep behind auth, or remove now that the app exists)?
- **Recommendation:** Per-device tokens + header-only API auth; keep the status page only until Phase 1 acceptance, then remove it. (Phase 1 is now accepted, so removal can be scheduled with implementation.)
- **Alternatives:** Keep the single shared token with a documented rotation procedure (simpler, weaker); per-device tokens but keep query auth for the page.
- **Impact:** The only authentication boundary between the private network and the agent ecosystem (G-S1, G-S2). Implementation is a security-boundary change — the design is complete; **implementation does not start without this decision.**
- **Urgency:** Medium — must be settled before Phase 2 adds write controls.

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
- **Impact:** Phase 4 (Multiple Environments) cannot advance at all without it; the second environment is also the planned always-on host for the bridge and the future phone gateway.
- **Urgency:** Low for Sprint 1; it is the long pole for Phase 4.

## Validation gates (owner actions — not decisions; tracked here so they are never lost)

| ID | Validation | Unlocks | State |
|---|---|---|---|
| V-01 | Mission Control in-app Desktop-mode test (Settings → Desktop → bridge endpoint + token in its field; confirm LIVE, then offline behavior) | R-04/R-05/R-08/R-09 verification; D-03 | ✅ VERIFIED (Dec 8, 2026) — the live board was viewed in-app in Desktop mode; LIVE leg verified. The offline-behavior leg was not exercised and stays UNVERIFIED (acceptance-pack exception 1) |
| V-02 | Smart-home plugin test: ask the assistant **in the desktop app** to list devices via the plugin's tools | R-29 verdict (retire the interim path or keep digging) | Pending — the S1-06 diagnosis is complete meanwhile (deliverable 12) |
| V-03 | PWA install check on a phone (Add to Home Screen; standalone launch) | R-10 verification | Pending — can be done in the same sitting as the V-01 offline leg |
