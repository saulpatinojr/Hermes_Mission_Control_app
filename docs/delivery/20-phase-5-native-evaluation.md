# 20 — Phase 5 Evaluation Package: Native, Wrapped, or PWA Continuation

**Project Hermes · December 2026 · Evaluation only — Phase 5 is NOT started**

This package evaluates the Phase 5 question (requirement R-19) without
starting Phase 5. No phase begins without the project owner's explicit
approval. Preparation, analysis, and planning may proceed within existing
authorization; a build decision is the owner's.

## 1. Question

Mission Control is today a progressive web app. Phase 5 asks whether the
long-term form should be: (A) continue as a PWA, (B) wrap the existing web
app in a native shell, or (C) build a native application. The directive is
explicit: do not assume native is automatically the best solution.

Devices in scope: phone, tablet, and headset (vision-class spatial
devices).

## 2. Verified current state (evidence base)

- Single codebase: one React + TypeScript + Vite application serves every
  form factor. There are no native, wrapper, or hybrid dependencies in the
  app package today — no Capacitor, Cordova, Tauri, React Native, or
  Electron packages are present. VERIFIED from the app manifest at the
  current main head.
- PWA form: the web app manifest declares standalone display, a dedicated
  icon set (including maskable icons), and a mobile-first shell with
  device-specific web-app meta tags. VERIFIED from the manifest and shell
  source.
- Capabilities delivered as a PWA so far: live board and request detail,
  operational controls with named confirmations, outputs and previews, an
  in-app notifications feed with an unread badge, Web Push (service-worker
  push and click-through handlers, a subscribe flow in Settings), and a
  multi-environment registry with per-environment identity and capability
  posture. Test suite at the Phase 4 landing: 129 tests passed, typecheck
  and build green, CI and CodeQL green on every landing head.
- Known PWA limits, observed not assumed: on one major mobile platform,
  Web Push requires the PWA to be installed to the home screen first —
  the app already classifies this honestly in its push UI. PWA install
  and on-device behavior for Phases 2–4 remain IMPLEMENTED BUT UNVERIFIED
  on a real device profile; that device check is the single largest open
  evidence gap for every option below, because all three options inherit
  the same underlying workflows.

## 3. Options

### A — PWA continuation
Keep the single web codebase; invest in PWA polish (install experience,
offline behavior, push reliability, wide-viewport layouts).
- Strengths: zero new toolchain; every Phase 1–4 feature already works in
  this form; instant updates with no store review; one codebase for phone,
  tablet, and desktop browsers; local-first bridge model unchanged.
- Weaknesses: platform push and background limits vary by OS and require
  installation on one platform; no store presence; headset browsers offer
  a 2D panel experience only, not spatial UI; some device APIs (advanced
  biometrics, background execution, widgets) are limited or unavailable.

### B — Wrapped (hybrid shell around the existing web app)
Package the same web app in a thin native shell (for example a
Capacitor-class wrapper) for phone and tablet, keeping the web UI and
adapter architecture intact.
- Strengths: reuses the existing codebase and tests almost entirely;
  unlocks store distribution, native push registration paths, and selected
  device APIs through plugins; one web UI still serves all form factors.
- Weaknesses: adds a second build/release pipeline, store review, signing,
  and plugin maintenance; the wrapper does not by itself improve the UI —
  it is the same web experience in a shell; headset support is not solved
  by a phone/tablet wrapper.

### C — Native application
A platform-native client (or a cross-platform native framework) built
against the same bridge contract.
- Strengths: full platform capabilities, best push/background/widget
  integration, and the only route to a genuinely spatial headset client.
- Weaknesses: highest cost by a wide margin — a second (or third)
  codebase, a second test and release pipeline, and feature parity work
  for everything Phases 1–4 already delivered; the bridge contract makes
  this feasible, but feasibility is not value; ongoing maintenance roughly
  doubles for every future feature.

## 4. Scoring (1 = poor, 5 = strong)

| Criterion | A PWA | B Wrapped | C Native |
|---|---|---|---|
| Reuse of Phases 1–4 work | 5 | 5 | 2 |
| Maintenance effort (higher = lighter) | 5 | 3 | 1 |
| Time to first improvement | 5 | 3 | 1 |
| Push / background capability | 3 | 4 | 5 |
| Phone experience | 4 | 4 | 5 |
| Tablet experience | 4 | 4 | 5 |
| Headset experience | 2 | 2 | 5 |
| Distribution / discoverability | 2 | 5 | 5 |
| Update speed / no review gate | 5 | 2 | 2 |

## 5. Recommendation

**Continue as a PWA now (Option A), and re-run this evaluation with device
evidence before committing to a shell or a native build.** Reasoning:

1. The deciding evidence does not exist yet: Phases 2–4 are implemented
   and repo/CI-verified but not yet verified on a real device profile.
   Choosing a wrapper or a native build before the owner has used the PWA
   on-device would spend the largest budget on the least information.
2. Nothing in Phases 1–4 is blocked by the PWA form. The one observed
   platform limit (installed-PWA requirement for push on one platform) is
   already handled honestly in the product.
3. The bridge contract is form-factor agnostic: the same authenticated
   API serves a future wrapper or native client unchanged, so deferring
   the decision costs nothing architecturally. The option stays open.
4. Headset is the only form factor where the PWA is structurally weak —
   and it is also the least validated need. A spatial client should be a
   separate, deliberate decision, not a by-product of the phone decision.

Trigger conditions to revisit: (a) the on-device verification of Phases
2–4 surfaces a PWA limit that blocks a core workflow; (b) store
distribution becomes a real requirement; (c) a headset workflow is
explicitly requested. Any of these reopens this evaluation with evidence.

## 6. What this package does not do

- It does not start Phase 5, authorize a wrapper or native build, create
  store accounts, or change any code.
- It does not close R-19: R-19 closes when the project owner accepts an
  option at the Phase 5 gate. This package is the written evaluation with
  a recommendation that the gate requires.
- Phase 6 (visual office screen) remains separately gated and untouched.

## 7. Decision needed (owner, at the Phase 5 gate — not urgent)

Accept Option A as the interim form and defer the wrapper/native decision
until after on-device verification, or direct a different option. Until
then, no Phase 5 build work is scheduled.
