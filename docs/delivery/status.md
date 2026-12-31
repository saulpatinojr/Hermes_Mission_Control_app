# Project Hermes — Status

Updated: December 16, 2026 · Health: AMBER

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
| 5 — Native apps | VERIFIED WORKING pipeline; iPhone install verified, other devices pending | Universal iOS/iPadOS and visionOS targets on the 27 SDKs; read path, write controls, request detail, outputs, and in-app notifications verified in CI; both signed apps uploaded to TestFlight in run #26; owner iPhone install verified (LIVE, identity verified, real board), iPad/Vision Pro installs pending; S5-07 native capability-verification/enablement flow landed in `891b4e1` and code-read-back verified, CI verified green on that head (iOS #28 unsigned simulator build and tests, CI #73, CodeQL #121; the roster/insights/appearance commit `fdc8b26` likewise green at iOS #27), a human-copy and discovery increment landed in `618ad94` (plain-language copy and human times, board brief, search and filters, agent recent work, share summary without connection details; marketing version remains 0.1.0), code-read-back verified; its first iOS CI runs (#29, #30) failed in the unsigned build-and-test job, and fix commit `33ffcfa` is verified green from the actual workflow runs (iOS #31 unsigned build and tests 21m 20s, TestFlight job skipped as designed on main; CI #76; CodeQL #124), a further native fix `1504566` (duplicate IDs in native insights) is verified green from the actual workflow runs (iOS #32 unsigned build and tests 21m 59s, TestFlight job skipped as designed on main; CI #77; CodeQL #125), the single TestFlight release carrying these increments succeeded from the release branch at `baaf77a` (iOS #33: unsigned build and tests 11m 6s, then archive and upload to TestFlight 13m 8s, both jobs successful; version remains 0.1.0) — build 0.1.0 (33) was verified available for testing in both apps on Dec 10, 2026; on-device enablement remains an owner check |
| 6 — Pixel Office in Mission Control | IMPLEMENTED BUT UNVERIFIED on device | Started Dec 10, 2026 at the project owner's explicit direction; native Living Office landed in `889fe64` from real bridge data only (honest running/blocked/review/queued/done-for-now/idle states, pulse card, agent detail, reduced motion, 6 targeted tests; version remains 0.1.0), verified green from the actual workflow runs (iOS #35, CI #80, CodeQL #128); the single TestFlight release carrying it (iOS #36, release branch `dd5786b`) completed successfully (unsigned build/tests plus iOS and visionOS archive/upload), and build 0.1.0 (36) was verified available for testing in both apps on Dec 10, 2026; on-device behavior remains an owner check |

### Native Living Office

**IMPLEMENTED BUT UNVERIFIED** on device. The native Office view groups the
existing agent roster into team desk areas, shows task states and a short pulse
from the loaded board, and keeps unknown bridge agents separate. It uses only
existing board, agent, event, and output data; activity and output recency is
limited to loaded records. Demo agents remain clearly labeled as sample data.
No bridge routes or background polling were added.

### Argon Phase 0 — event spine

**VERIFIED WORKING at fixture, live-contract, and CI level; native client
landed and CI-green, on-device behavior unverified.** Commit `34dbf3a` (Dec 10, 2026) evolves the existing
bridge events into an ordered, resumable spine: a one-transaction snapshot,
paged events after a cursor, and a server-sent-events stream with
Last-Event-ID resume, heartbeat, bounded buffer and stream caps, and an
honest `409 snapshot_required` for old, future, or mismatched cursors.
Sequence numbers are the store's native event ids; stream authentication
is header-only. The spine fixture probe passes 20/20 (resume without loss
or duplication, restart mid-stream, snapshot plus events equals the board,
caps and 409 cases), and the actual workflow runs for `34dbf3a` are green:
CI #81 and CodeQL #129, both successful with no failing jobs (no iOS
workflow ran for this bridge-only commit). Known honest gaps stand:
comments and runs are only partially represented in the event log, and
output files have no event record. Version remains 0.1.0; no invented
telemetry. The native live-update client landed in `d21e494` with fixes
`b55bd8b` and `034e8ff`; after two failed iOS runs (#37, #38, unit tests),
head `034e8ff` is verified green from the actual workflow runs (iOS #39
unsigned build and tests, CI #85, CodeQL #133; TestFlight job skipped as
designed on main). Argon Phase 1/2 bridge extensions landed in `3fc0085`
(derived pressure counters with basis and no score, output provenance,
add-on inventory with enabled state honestly unknown; queued directives
design-only and plan-only fork unsupported — no fake endpoints), verified
green in CI #84 and CodeQL #132. On-device streaming behavior remains an
owner check.

Argon Phase 1A (native Drafting Floor and task triage) landed in
`11cbeb5`, `9200e65`, and `2c7df90`, with a test-only fixture correction in
`c5c7943`. It includes the deterministic representative-task selection fix.
Head `c5c7943` is verified green from the actual workflow runs: iOS #44
(unsigned build and tests, 18m 46s; TestFlight job skipped as designed on
main), CI #90, and CodeQL #138. On-device behavior remains IMPLEMENTED BUT
UNVERIFIED; version remains 0.1.0.

Argon Phase 1B (labelled workload/pressure counters with no score or
percentage, plus document proxy and output-provenance surfaces, in `ios/`)
landed in `545df4a`, with fixes `765cc5a` and
`6f51d1f`. Verified green from the actual
workflow runs on Dec 11, 2026: iOS #47 successful at 00:20 CT (unsigned iOS
build, iPhone tests, iPad tests, and visionOS build all successful;
TestFlight job skipped), CI #93 successful, and CodeQL #141 successful. On-device behavior remains IMPLEMENTED BUT UNVERIFIED; version remains 0.1.0.

Argon Phase 2A (adaptive native shell and recorded activity over the
existing event spine, in `ios/`) landed in `ac1d228` with a test-only
correction in `606eed7`. Verified green from the actual workflow runs on
Dec 11, 2026: iOS #49 successful (unsigned iOS build, iPhone tests, iPad
tests, and visionOS build all successful; TestFlight job skipped), CI #95
successful, and CodeQL #143 successful. On-device behavior remains
IMPLEMENTED BUT UNVERIFIED; version remains 0.1.0.

Argon Phase 2B (native add-ons surface showing installed add-ons only,
with enabled state left unknown, plus a local plan simulation, in `ios/`;
no directive endpoint) landed in `91dd636`. Verified green from the actual
workflow runs on Dec 11, 2026: iOS #50 successful (unsigned iOS build,
iPhone tests, iPad tests, and visionOS build all successful; TestFlight job
skipped), CI #96 successful, and CodeQL #144 successful. On-device
behavior remains IMPLEMENTED BUT UNVERIFIED; version remains 0.1.0.

Argon Phase 3 (native frequently-opened and sound stubs, both off by
default, local to the device, with a single "Turn off and forget" control,
in `ios/`) landed in `3c9783c`. Verified green from the actual workflow
runs on Dec 11, 2026: iOS #51 successful (unsigned iOS build, iPhone tests,
iPad tests, and visionOS build all successful; TestFlight job skipped),
CI #97 successful, and CodeQL #145 successful. On-device
behavior remains IMPLEMENTED BUT UNVERIFIED; version remains 0.1.0.

The Argon increments were then carried in a single TestFlight release: release branch `4db1ec0`, iOS workflow #52 successful on Dec 11, 2026 — unsigned iOS build, iPhone and iPad unit tests, and visionOS build all successful, followed by successful iOS and visionOS archive and TestFlight upload steps. Upload success does not establish App Store Connect processing or TestFlight availability, which remain unverified; on-device behavior remains IMPLEMENTED BUT UNVERIFIED and version remains 0.1.0.

A native performance increment (memoized derived state with revision
caching, viewport isolation, publish guards, and shared date formatters,
in `ios/`) landed in `7c0625b` with a one-line view-return correction in
`8fc0676`. Verified green from the actual workflow runs on Dec 11, 2026:
iOS #54 successful (unsigned iOS build, iPhone tests, iPad tests, and
visionOS build all successful; TestFlight job skipped), CI #100
successful, and CodeQL #148 successful. It was then carried in a
TestFlight release at the project owner's explicit direction: release
branch `38b1f96`, iOS workflow #55 successful on Dec 11, 2026 — unsigned
iOS build, iPhone and iPad tests, and visionOS build, followed by
successful iOS and visionOS archive and TestFlight upload steps; build
0.1.0 (55). Upload success does not establish App Store Connect
processing or TestFlight availability, which remain unverified;
on-device performance remains IMPLEMENTED BUT UNVERIFIED; version remains
0.1.0.

## Pipeline trust (December 16, 2026)

A repository and pipeline review on December 16, 2026 found that checks were
advisory only: `main` had no protection, 98 of the last 100 commits were
direct pushes, code scanning covered workflow files alone, every open
Dependabot npm update failed at install, and the TestFlight job had no
approval gate. The following landed on `main` in pull request 41 (merge
commit `bb19874`), **VERIFIED WORKING in CI** on its final head `92d7f0c`
(CI, CodeQL for three languages, iOS run #82 with iPhone tests, iPad tests
and both simulator builds, all successful):

- Every action in `ci.yml` and `ios.yml` pinned to a commit; job timeouts,
  concurrency and read-only token permissions; Node and pnpm pinned in one
  place.
- CodeQL analyses Python and JavaScript/TypeScript as well as workflows
  (Swift is not analysed). This settles the scope half of D-01.
- Dependabot npm updates run from the workspace root only. **UNVERIFIED**
  until Dependabot's next run shows an update that installs.
- iOS: iPhone tests, iPad tests and the simulator builds are separate jobs;
  each uploads its log and result bundle; XcodeGen is a pinned,
  checksum-verified release. Of the 14 most recent failed iOS runs before
  this change, 12 were real compile or assertion failures and 2 were tests
  stalling on a throwaway `UserDefaults` suite; tests now use an in-memory
  store. One green run does not establish that the stall is gone.
- Bridge probe: a random failure (about 1 pairing code in 600) in the
  test-only QR decoder adapter was reproduced and fixed; 0 failures in 6,000
  codes afterwards.
- Release flow: a TestFlight release starts only from an `ios-v<version>` tag
  on a commit that is on `main`. **IMPLEMENTED BUT UNVERIFIED**: the release
  jobs cannot run on a pull request, so the first real tag is their first
  run. The `release-testflight` branch no longer triggers anything.

Still open from that review:

- **Repository settings (owner):** a ruleset requiring a pull request and the
  passing checks on `main`, the `testflight` environment's required reviewer,
  and a rule limiting who can create `ios-v*` tags. None can be set from a
  pull request, and none is in place.
- **Bridge safety (pull request 42, merge commit `d4608d3`): IMPLEMENTED,
  NOT DEPLOYED.** Shared token by header only, the Phase 0 page removed, the
  Hermes command started without a shell, logs without token lengths, an
  optional origin allowlist, and a `protocol_version` in `/api/health`.
  Verified by the bridge probes in CI on Linux and by CodeQL's Python
  analysis; not verified on Windows or on the host. Nothing reaches the host
  until the bridge file is copied there. Before that: confirm `hermes`
  resolves to an executable rather than a batch file, and rotate the shared
  token if it was ever opened in a URL.
- **Not started:** client checks of `protocol_version`, retiring the shared
  token, a cross-stack contract test covering bridge, web and native
  together, and a decision on the Replit-side packages (see the correction
  below).

**Correction, December 17, 2026.** Earlier versions of this page, and several
pull request descriptions from December 16 and 17, called
`artifacts/api-server`, `artifacts/mockup-sandbox`, `lib/db` and `lib/api-*`
"unused Replit scaffold". That was inferred from the repository and was wrong
for the API server. Checked against the Replit deployment on December 17:

- The Replit app is published and live. Per `.replit` and
  `artifacts/api-server/.replit-artifact/artifact.toml`, the deployment
  builds and runs `artifacts/api-server` in production, and the live site
  answers its `/api/healthz` route. **VERIFIED WORKING** as a deployed
  service. It serves only that health route, and the Mission Control app does
  not call it; board data still reaches the app only through the bridge.
- `artifacts/mockup-sandbox` is a development-only Replit canvas with no
  production service.
- `lib/db` has an empty schema, which `scripts/post-merge.sh` still pushes on
  every merge in the Replit workspace. `lib/api-*` are the generated clients;
  the API server's health route is their only consumer.
- The live build predates the December 16 and 17 changes on `main`: the
  Replit workspace had not pulled them when checked. The API server's `pino`
  10 and `pino-http` 11 update was built, started and health-checked locally
  before merging, but has **not run on Replit**.

## Open items

- **Owner validations:** iPad and Vision Pro TestFlight installs (iPhone install verified), plus S5-07 on-device control enablement once a build containing it is released; in-app Phase 2/3/4 checks;
  Web Push permission and closed-app delivery; V-02 smart-home plugin test;
  V-03 PWA install and the Phase 1 offline leg.
- **PARTIAL:** S1-08 repository hygiene — `LICENSE` (MIT) and the SECURITY.md
  contact (GitHub private vulnerability reporting, no email, no promised
  response time) are in place as of December 16, 2026; template leftovers
  remain. The Replit-side packages are not leftovers: the Replit deployment
  runs the API server (see the December 17 correction above). S1-03 local duplicate-decomposition safeguard is implemented and
  replay-verified; the atomic claim and uniqueness constraint remain an
  upstream dispatcher fix.
- **DEFERRED:** S1-02 service startup automation, at the project owner's word.
- **Decisions:** D-01 code-scanning language coverage, D-04 repository
  settings and SECURITY.md contact, D-05 second-environment preparation,
  and the owner's Apple portal step for native push. The native push app
  leg, bridge registration, planning core, delivery-outcome handling,
  and the extension-profile release-workflow update are VERIFIED WORKING
  in CI (latest: commit `3bd496e`, CI #127, CodeQL #175, iOS #71 with
  unsigned build, iPhone and iPad tests, and visionOS build; TestFlight
  skipped on main). The bridge now also signs and sends to Apple when the
  owner's key is set on the host (`bridge/native_push_apns.py`), proven with
  a stand-in for Apple only; on-device push remains IMPLEMENTED BUT
  UNVERIFIED until the key exists and a phone receives one.
- **125% proposals:** P-01 standing bridge-contract gate is implemented
  in commit `d55a6fe` — CI gains a bridge-fixture job alongside the
  unchanged app job, running the fixture contract, event-spine, and
  Phase 1/2 bridge probes; CI #86 and CodeQL #134 succeeded on that
  commit, with all three probe steps successful at step/job level
  (job log text was not inspected). P-02 stack supervisor is not
  implemented as proposed. P-04 reconnect delta is implemented in commit `3baf85b`:
  after a cached-board fallback, the first live board is compared
  per environment and a dismissible notice reports completed, new,
  removed, and other status changes only when nonzero; live-to-live
  refreshes and Demo mode show no notice. Code and tests were read
  back from the repository (133 app tests and typechecks reported in
  the commit); on-device observation remains pending. P-08 is
  implemented as deliverable 21, the living verified-API inventory.
  P-03 bridge leg is VERIFIED WORKING in CI (December 12, 2026,
  commit `7c83056`; CI #119, CodeQL #167): dispatch accepts an optional
  idempotency key with a bounded bridge-owned replay window,
  authorization before replay records, and no-key behaviour unchanged.
  P-07 bridge leg is VERIFIED WORKING in CI (December 12, 2026, commit
  `787fca3`; CI #120, CodeQL #168): `/api/agents` keeps per-profile run
  counts and `last_active` and adds the recent task id/status plus a
  store-evidence working, blocked, or idle state, with idle-since for
  idle profiles. The web display (`be9b927`; CI #121, CodeQL #169) and
  native display (`0d197dc` plus fix `543cc80`; CI #123, CodeQL #171,
  iOS #70 with unsigned build, iPhone and iPad tests, and visionOS
  build) are VERIFIED WORKING in CI; older bridge responses without
  the new fields show no invented state. In-app and on-device
  observation remain pending. P-06's model-routing
  policy is adopted in
  deliverable 14, and this page implements P-05.

## Reading the classifications

VERIFIED WORKING means fresh evidence exercised the claimed behavior.
IMPLEMENTED BUT UNVERIFIED means the build and available automated or
contract evidence are complete, while the named owner/device observation
has not happened. A green CI run is never presented as an on-device check.
