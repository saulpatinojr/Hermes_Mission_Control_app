# 08 — Decision Register

**Project Hermes · Sprint 0 · Directive §18-H · December 8, 2026**

Per Saul's operating rule, this register holds **only** items where advancement is truly 0% without him. Everything else has been decided and documented in the backlog. Saul's pending *validations* (not decisions) are listed at the end for completeness — work proceeds around them at IMPLEMENTED BUT UNVERIFIED.

## Decisions

### D-01 — CodeQL TypeScript coverage
- **Question:** `.github/workflows/codeql.yml` scans `actions` only; the TypeScript app is unscanned. Koda's GitHub app lacks Workflows permission, so Koda cannot push the fix. Who lands the one-line change (`language: [actions, javascript-typescript]`)?
- **Recommendation:** Saul makes the edit in the GitHub web UI (~2 minutes) — or authorizes the alternate route: the change committed through the Replit workspace's git (Saul's own credentials), the same route planned for the CI workflow (S1-05c).
- **Alternatives:** Leave it (a known blind spot over the whole codebase); fold it into S1-05c's Replit-route work without a separate decision.
- **Impact:** Security scanning coverage (G-S4). **Urgency:** Low–Medium — no TS-specific findings are being *missed* today that block Sprint 1, but the gap should not survive Phase 2.

### D-02 — Bridge credential model (security boundary)
- **Question:** Approve the target model S1-04 will design toward: per-device tokens, header-only auth for the API (retire `?token=`), and the fate of the bridge's built-in spike page (keep behind auth, or remove now that the app exists)?
- **Recommendation:** Per-device tokens + header-only API auth; keep the spike page only until Phase 1 acceptance, then remove it.
- **Alternatives:** Keep the single shared token with a documented rotation procedure (simpler, weaker); per-device tokens but keep query auth for the page.
- **Impact:** The only authentication boundary between the tailnet and Saul's agent ecosystem (G-S1, G-S2). Implementation is a Level 3 security-boundary change — design proceeds in Sprint 1; **implementation does not start without this decision.**
- **Urgency:** Medium — must be settled before Phase 2 adds write controls.

### D-03 — Phase 1 acceptance — ✅ DECIDED Dec 8, 2026 ~2:00 AM CT
- **Decision:** Saul signed off Phase 1 ("i want to provide sign off of phase 1 to avoid the gate for phase 2"). Phase 1 is **accepted**, with the named exceptions carried in the acceptance pack (deliverable 10): the R-09 offline leg and V-03/R-10 PWA install remain UNVERIFIED, and S1-02 reboot-proofing stays deferred at Saul's word.
- **Impact:** The Phase 2 gate is LIFTED — Phase 2 design and supported-API verification (S2-04) may begin as soon as Sprint 1 closes. Phase 2 scope items that cross the autonomy gates (notably D-02, the bridge credential model, before any write controls) still require Saul's explicit approval; this sign-off does not pre-approve them.
- **Evidence:** Acceptance pack = deliverable 10 (S2-01 / issue #25), assembled Dec 8, 2026 with a fresh green contract probe and fresh stack check.

### D-04 — Repository settings only Saul can set
- **Question:** (a) Enable branch protection on `main` (require a PR; add the typecheck check once S1-05c lands)? (b) Create the labels from `.github/labels.json` and enable Discussions (the open TEMPLATE.md checklist)? (c) What contact + response target goes into SECURITY.md?
- **Recommendation:** Yes to protection (it also disciplines the Replit direct-push path); yes to labels; Discussions optional — Saul's call; SECURITY.md contact = Saul's preferred channel, stated in his words.
- **Impact:** Delivery-workflow integrity (R-34, G-S3) and repo hygiene (G-D4).
- **Urgency:** Low — none of it blocks Sprint 1 execution.

### D-05 — Desktop backup-list review (Phase 4 gate)
- **Question:** Has Saul reviewed `DESKTOP-BACKUP-LIST.md` (copy in `Desktop\Desktop-Snapshot-2026-12-06\` on the ASUS desktop) and approved proceeding toward the wipe/rebuild — after the outstanding Docker Desktop data check?
- **Recommendation:** Review when at the desktop; the wipe itself remains a separate, later go/no-go.
- **Impact:** Phase 4 (Multiple Environments) cannot advance at all without it; the desktop is also the planned always-on host for the bridge and the future phone gateway.
- **Urgency:** Low for Sprint 1; it is the long pole for Phase 4.

## Validation gates (Saul's actions — not decisions; tracked here so they are never lost)

| ID | Validation | Unlocks | State |
|---|---|---|---|
| V-01 | Mission Control in-app Desktop-mode test (Settings → Desktop → `https://ltsurulta.taila0f99b.ts.net` + bridge token; confirm LIVE, then offline behavior) | R-04/R-05/R-08/R-09 verification; D-03 | ✅ VERIFIED Dec 8, 2026 ~1:58 AM CT — Saul viewed the live board in-app (Desktop mode); LIVE leg verified. The offline-behavior leg was not exercised and stays UNVERIFIED (acceptance-pack exception 1) |
| V-02 | HA plugin test: ask Hermes **in the desktop app** to list lights/entities | R-29 verdict (retire the custom skill or keep digging) | Pending — S1-06 diagnosis proceeds meanwhile |
| V-03 | PWA install check on iPhone (Add to Home Screen; standalone launch) | R-10 verification | Pending — can be done in the same sitting as V-01 |
