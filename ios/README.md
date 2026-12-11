# Mission Control — native iOS client

The native client for Hermes Mission Control, built against the
same bridge contract as the web client. Universal across iPhone and
iPad, with a visionOS app target on the same codebase.

- **Bundle ids:** `com.hybridcloudworks.missioncontrol` (iOS),
  `com.hybridcloudworks.missioncontrol.vision` (visionOS)
- **Targets:** iOS 27.0 (iPhone + iPad), visionOS 27.0 — built with
  the latest official 27 SDKs
- **Project generation:** [XcodeGen](https://github.com/yonaskolb/XcodeGen)
  (`project.yml` is the source of truth; the `.xcodeproj` is generated
  and not committed)

## Increment 1 — scaffold + read path

- Environment registry mirroring the web client's model
  (`hermes.environments.v1` shape): named bridge environments with one
  active selection; **Demo is a separate axis**, never a registry
  entry, and demo data is labeled on every screen.
- Per-environment capability posture: effective capabilities are the
  bridge contract baseline intersected with the environment's own
  verified set. New environments start in **read posture**.
- Bridge client (read-only in this increment):
  - `GET /api/health` unauthenticated, including the `environment`
    identity object and the identity handshake — first sight records
    the identity; a different reported id is a **mismatch**, which
    disables writes while reads continue.
  - `GET /api/board` authenticated with the `X-Bridge-Token` header.
    The token is entered in Settings and stored in the **Keychain**;
    it is never placed in a URL.
- Board screen rendering the live task list from the active
  environment, with LIVE / CACHED / OFFLINE honesty states and a
  per-environment board cache.
- URL rules match the web client: https anywhere, http only on
  loopback hosts, no credentials or `token` parameter in the URL.

No write controls exist in increment 1 — the read path lands first,
as it did for the web client.

## Build

```sh
brew install xcodegen
cd ios
xcodegen generate
xcodebuild build -project MissionControl.xcodeproj \
  -scheme MissionControl \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO
xcodebuild build -project MissionControl.xcodeproj \
  -scheme MissionControlVision \
  -destination 'generic/platform=visionOS Simulator' \
  CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ios.yml`) runs on the `xcode-27` runner image
with Xcode 27.2 selected: it generates the project, builds the iOS
app for the simulator, runs the unit tests on an iPhone simulator
and an iPad simulator, and builds the visionOS app for the visionOS
simulator — all unsigned — for every change under `ios/`.

## Release — signing and TestFlight

A separate, manually dispatched job in the same workflow
(**Actions → iOS → Run workflow**) archives each app with manual
signing and uploads it straight to App Store Connect / TestFlight.
The unsigned CI above is never used for releases, and the release
job never runs automatically.

How it works:

- Signing is **manual**: the job imports an Apple Distribution
  certificate and the App Store provisioning profiles from
  repository secrets into a temporary keychain, archives with
  `CODE_SIGN_STYLE=Manual`, and exports with
  `ExportOptions.plist` (`method: app-store-connect`,
  `destination: upload`), authenticating the upload with an App
  Store Connect API key — no fastlane, only `xcodebuild`.
- Team: `Z25PQY5FWY`, held in the repository **variable**
  `APPLE_TEAM_ID` and in `ExportOptions.plist` / `project.yml`.
  The Team ID is a public identifier, not a credential.
- The build number for each release run is the Actions run number
  (`CURRENT_PROJECT_VERSION`), so every upload is unique.
- Provisioning profiles are matched by name in
  `ExportOptions.plist`: `Mission Control App Store` (iOS) and
  `Mission Control Vision App Store` (visionOS).

Repository configuration the job expects (Settings → Secrets and
variables → Actions). Secret **values** are never committed; only
these names are:

| Name | Kind | Contents |
| --- | --- | --- |
| `APPLE_TEAM_ID` | Variable | Team ID (`Z25PQY5FWY`) |
| `ASC_API_KEY_ID` | Secret | App Store Connect API key ID |
| `ASC_API_ISSUER_ID` | Secret | App Store Connect API issuer ID |
| `ASC_API_KEY_P8` | Secret | Base64 of the API key's `.p8` file |
| `DISTRIBUTION_CERT_P12` | Secret | Base64 of the distribution `.p12` |
| `DISTRIBUTION_CERT_PASSWORD` | Secret | Password for that `.p12` |
| `PROVISIONING_PROFILE_IOS` | Secret | Base64 of the iOS `.mobileprovision` |
| `PROVISIONING_PROFILE_VISIONOS` | Secret | Base64 of the visionOS `.mobileprovision` |

## Living Office

The Office tab presents the loaded agent roster as team desk areas, with
working, blocked, review, queued, done-for-now, and idle states derived from
the current board. Agents without a roster team remain in a separate area.
The “Right now” pulse uses only loaded tasks, activity events, and outputs;
it does not infer finish times from task creation dates or imply that a
partially loaded feed is complete. Demo characters come only from Demo data.
The existing roster and Insights views remain reachable from Office.
The workload card counts board tasks and labels extra recorded activity as
derived information, not a measurement of the machines. Output markers come
from the loaded output feed; detailed provenance is checked when opened, and
previews remain an explicit, capability-gated action. Files can change without
the board knowing, so the client shows only what the bridge last reported.

## Plain-language document summaries

Documents may start with an **In plain terms** section containing **What this
is**, **What I did**, **What it means**, and **Needs you?**. The app shows these
notes when they are present. Otherwise, it uses only the available task,
agent, and document text, and says when a summary cannot be supported. The
original document stays unchanged below the summary.

## Native live updates

While the app is open, a supported bridge can notify the native app that
the board changed. The app then reloads the current board and any eligible
loaded feeds; it does not treat notifications as historical task records.
If the bridge does not support live updates or the connection is interrupted,
the app checks regularly while it is open. No background updates are claimed.

## Later increments

1. Write controls with named confirmations, enabled per environment
   only after that environment's own verification.
2. Request detail, outputs, and notifications — including native
   push via APNs.
3. visionOS-specific UI polish (the visionOS target shares the
   SwiftUI sources today and compiles as-is).
