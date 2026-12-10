# Project Hermes — Status

**Updated: December 10, 2026 · Health: AMBER**

This is the living status page proposed as P-05 in deliverable 07. It
summarizes the two products at product level; the recovery backlog
(deliverable 05) remains the detailed evidence record, and the decision
register (deliverable 08) holds owner decisions and validations.

## Phase status

| Phase | Classification | Evidence summary |
|---|---|---|
| 1 — Read-only Mission Control | VERIFIED WORKING, with named exceptions | Accepted December 8, 2026 (D-03); offline behavior and PWA install checks remain unverified |
| 2 — Operational Controls | IMPLEMENTED BUT UNVERIFIED in-app | Bridge write controls live-verified, including idempotent create and composite Stop; full web control set enabled; owner in-app check pending |
| 3 — Outputs & Notifications | IMPLEMENTED BUT UNVERIFIED in-app | Outputs, notifications feed, acceptance replay, and Web Push bridge/app legs verified at code, fixture, CI, or live-contract level as recorded in S3-02–S3-05; owner device checks pending |
| 4 — Multiple Environments | IMPLEMENTED BUT UNVERIFIED on device | Bridge identity, environment registry, migration, per-environment posture/caches/cursors, and mismatch handling verified in tests/fixtures and CI; a second real environment and owner device replay remain |
| 5 — Native apps | IMPLEMENTED BUT UNVERIFIED for this increment | Earlier read/write/detail/output/notification work has iOS CI and TestFlight evidence; appearance, roster, insights, owner-driven controls, human copy, the board brief, search and filters, agent recent work, and share summary are implemented; CI and device checks for this increment are pending. Marketing version remains 0.1.0 |
| 6 — Pixel Office in Mission Control | NOT STARTED | Phase-gated; no phase start has been authorized |

## Open items

- **Owner validations:** TestFlight processing, internal-tester setup, and
  installs on iPhone, iPad, and Vision Pro; in-app Phase 2/3/4 checks;
  Web Push permission and closed-app delivery; V-02 smart-home plugin test;
  V-03 PWA install and the Phase 1 offline leg.
- **PARTIAL:** S1-08 repository hygiene — SECURITY.md waits on D-04 contact
  wording. S1-03 local duplicate-decomposition safeguard is implemented and
  replay-verified; the atomic claim and uniqueness constraint remain an
  upstream dispatcher fix.
- **DEFERRED:** S1-02 service startup automation, at the project owner's word.
- **Decisions:** D-01 code-scanning language coverage, D-04 repository
  settings and SECURITY.md contact, D-05 second-environment preparation,
  and D-07 native push credential/security model. Native push was explicitly
  outside S5-06; the native notifications feed is in-app only.
- **125% proposals still open or only partly realized:** P-01 standing
  bridge-contract gate and P-02 stack supervisor are not implemented as
  proposed. P-04 reconnect delta is implemented in commit `3baf85b`:
  after a cached-board fallback, the first live board is compared
  per environment and a dismissible notice reports completed, new,
  removed, and other status changes only when nonzero; live-to-live
  refreshes and Demo mode show no notice. Code and tests were read
  back from the repository (133 app tests and typechecks reported in
  the commit); on-device observation remains pending. P-08 is
  implemented as deliverable 21, the living verified-API inventory.
  P-03 is partly realized through mandatory idempotent task creation;
  P-07's Agents data exists, without a separate claim that every proposed
  heartbeat field is present. P-06's model-routing policy is adopted in
  deliverable 14, and this page implements P-05.

## Reading the classifications

VERIFIED WORKING means fresh evidence exercised the claimed behavior.
IMPLEMENTED BUT UNVERIFIED means the build and available automated or
contract evidence are complete, while the named owner/device observation
has not happened. A green CI run is never presented as an on-device check.
