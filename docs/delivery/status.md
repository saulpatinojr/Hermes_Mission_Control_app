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
| 5 — Native apps | VERIFIED WORKING pipeline; iPhone install verified, other devices pending | Universal iOS/iPadOS and visionOS targets on the 27 SDKs; read path, write controls, request detail, outputs, and in-app notifications verified in CI; both signed apps uploaded to TestFlight in run #26; owner iPhone install verified (LIVE, identity verified, real board), iPad/Vision Pro installs pending; S5-07 native capability-verification/enablement flow landed in `891b4e1` and code-read-back verified, CI verified green on that head (iOS #28 unsigned simulator build and tests, CI #73, CodeQL #121; the roster/insights/appearance commit `fdc8b26` likewise green at iOS #27), a human-copy and discovery increment landed in `618ad94` (plain-language copy and human times, board brief, search and filters, agent recent work, share summary without connection details; marketing version remains 0.1.0), code-read-back verified; its first iOS CI runs (#29, #30) failed in the unsigned build-and-test job, and fix commit `33ffcfa` is verified green from the actual workflow runs (iOS #31 unsigned build and tests 21m 20s, TestFlight job skipped as designed on main; CI #76; CodeQL #124), a further native fix `1504566` (duplicate IDs in native insights) is verified green from the actual workflow runs (iOS #32 unsigned build and tests 21m 59s, TestFlight job skipped as designed on main; CI #77; CodeQL #125), the single TestFlight release carrying these increments succeeded from the release branch at `baaf77a` (iOS #33: unsigned build and tests 11m 6s, then archive and upload to TestFlight 13m 8s, both jobs successful; version remains 0.1.0) — upload success is verified, App Store Connect processing/availability is not yet verified, and on-device enablement remains pending that build becoming available |
| 6 — Pixel Office in Mission Control | NOT STARTED | Phase-gated; no phase start has been authorized |

### Native Living Office

**IMPLEMENTED BUT UNVERIFIED** pending CI and owner device checks. The
native Office view groups the existing agent roster into team desk areas,
shows task states and a short pulse from the loaded board, and keeps unknown
bridge agents separate. It uses only existing board, agent, event, and output
data; activity and output recency is limited to loaded records. Demo agents
remain clearly labeled as sample data. No bridge routes or background polling
were added.

## Open items

- **Owner validations:** iPad and Vision Pro TestFlight installs (iPhone install verified), plus S5-07 on-device control enablement once a build containing it is released; in-app Phase 2/3/4 checks;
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
