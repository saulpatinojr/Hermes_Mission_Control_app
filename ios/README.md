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
with Xcode 27.2 selected, unsigned, for every change under `ios/`. It
runs three independent jobs, so one failure does not hide the others:

- **Unit tests (iPhone simulator)** and **Unit tests (iPad simulator)** —
  each generates the project, waits for its simulator to finish booting,
  runs the unit tests, and uploads the xcodebuild log and the `.xcresult`
  bundle as an artifact (kept 14 days).
- **Build (iOS and visionOS simulators, unsigned)** — builds both apps.

CI installs a pinned XcodeGen release with a verified checksum
(`ios/scripts/install-xcodegen.sh`); change the version and checksum
there together. Unit tests that need preferences use `InMemoryDefaults`
(`MissionControlTests/InMemoryDefaults.swift`) rather than a real
`UserDefaults` suite, so they do not depend on simulator services.

## Release — signing and TestFlight

A release is a **tag on `main`**. Nothing else starts one: there is no
release branch, and a run started from a branch only builds and tests.

To release:

1. Merge the work to `main` and wait for the checks to pass.
2. Make sure `MARKETING_VERSION` in `project.yml` is the version you mean
   to ship.
3. Tag the commit on `main` as `ios-v<version>`, or `ios-v<version>-<n>`
   for a further build of the same version, and push the tag:

   ```sh
   git tag ios-v0.1.0-2 <commit-on-main>
   git push origin ios-v0.1.0-2
   ```

   Pushing the tag uploads both apps. To upload only one, run the
   workflow by hand instead (**Actions → iOS → Run workflow**), pick the
   tag under **Use workflow from**, and choose the app.

What the workflow then does, in order:

- **Check the release tag** (`ios/scripts/release-guard.sh`) refuses the
  release unless the tag has that form, its version equals
  `MARKETING_VERSION`, and the tagged commit is on `main`.
- **Unit tests and simulator builds** run on the tagged commit.
- **Archive and upload to TestFlight** runs in the `testflight`
  environment, one upload at a time. A required approval and a
  restriction to `ios-v*` tags are set on that environment in the
  repository settings, not in this file.
- **Record the release** creates a GitHub pre-release on the tag with the
  version, build number, commit and workflow run, so every TestFlight
  build can be traced to its commit. It records that the upload was
  accepted, not that App Store Connect finished processing it.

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
  (`CURRENT_PROJECT_VERSION`), so every upload is unique. Re-running a
  finished release run reuses its number, which App Store Connect
  rejects; push a new tag instead.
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
| `PROVISIONING_PROFILE_NOTIFICATION_SERVICE_IOS` | Secret | Base64 of the iOS notification service profile |
| `PROVISIONING_PROFILE_NOTIFICATION_SERVICE_VISIONOS` | Secret | Base64 of the visionOS notification service profile |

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

A normal start says **Connecting**. **Reconnecting** appears only after a
connection was lost or an attempt failed. When the bridge does not answer,
including when the app was opened while it was down, the app shows the saved
copy and keeps asking the health address, waiting a random time of up to 30
seconds between attempts. The first answer triggers one normal refresh and
opens live updates again. A refused credential (401 or 403) stops the attempts,
because the answer would not change. A short look at Control Center or a
notification keeps the connection open; sending the app to the background
closes it.

## Native push notifications

Push is opt-in in Settings. The app asks for permission only after a person
turns it on there. Task names are off by default. Demo never registers for push.
Each saved connection has its own on/off setting and choices for finished work,
stuck or waiting work, approval requests, and failures. Time-sensitive delivery
for `needs_approval` notifications is a separate setting, applies only to that
kind, and is off by default.

The registration contract with the bridge is:

| Request | Fields |
| --- | --- |
| `PUT /api/push/subscription` | `device_token` (Apple-provided token), `platform` (`ios` or `visionos`), `topic` (the app bundle ID), `preferences` (`finished`, `stuck`, `needs_approval`, `failed`, `time_sensitive_approval` booleans), and `show_task_names` (boolean) |
| `DELETE /api/push/subscription` | `device_token`, `platform`, and `topic` |
| Successful registration response | `registered` is `true`; `sending` says whether the bridge has an Apple key and can send. Without it the app says the device is ready but the computer is not. |
| Successful removal response | `registered` is `false` |

Both requests use the existing authenticated connection and its
`X-Bridge-Token` header, or `X-Device-Credential` on a device the computer
approved; neither is ever placed in a URL. The device token
is sent only in the authenticated request body. A bridge that does not support
these requests is shown as unable to send notifications; the app does not claim
that registration succeeded.

Remote notifications use `aps.alert.title`, `aps.alert.body`, and
`aps.mutable-content`, plus only `agent_id`, `event_kind`, and `task_id` as
custom fields. Event kinds are `finished`, `stuck`, `needs_approval`, and
`failed`. The sender supplies plain title and body text and leaves task names
out unless `show_task_names` is on. The notification service adds a bundled
agent picture; it does not fetch pictures from a network.

The iOS app bundle ID is
`com.hybridcloudworks.missioncontrol`; the visionOS app bundle ID is
`com.hybridcloudworks.missioncontrol.vision`. Their notification service
extension bundle IDs are
`com.hybridcloudworks.missioncontrol.notificationservice` and
`com.hybridcloudworks.missioncontrol.vision.notificationservice`.
The picture generator is `scripts/generate-agent-pictures.py`; run it from
the `ios` directory to recreate the bundled PNG files.

Enable the Push Notifications capability on both app bundle IDs. The app
targets use the `aps-environment` entitlement with `development` for Debug
and `production` for Release. They need push-enabled versions of the existing
`Mission Control App Store` and `Mission Control Vision App Store` profiles.
The service extensions need separate profiles named
`Mission Control Notification Service App Store` and
`Mission Control Vision Notification App Store`. The existing
`PROVISIONING_PROFILE_IOS` and `PROVISIONING_PROFILE_VISIONOS` secret names
remain, with their values replaced by the regenerated app profiles. The
extension profiles require new `PROVISIONING_PROFILE_NOTIFICATION_SERVICE_IOS`
and `PROVISIONING_PROFILE_NOTIFICATION_SERVICE_VISIONOS` secrets. No profile
or secret value is included here. The manual release workflow now checks and
installs each extension profile when its matching app target is selected. A
signed build still cannot succeed until the owner completes the required portal
steps and supplies the profiles. Unsigned simulator builds do not need
provisioning profiles.

The tap-through data does not identify which saved connection sent a
notification. The app opens the task on the currently selected connection;
if the task link is missing, it says to check the work board. If the task ID is
not found on the selected connection, task details say “Couldn't find this
task.” The app cannot guarantee a match from another connection because the
notification does not identify its connection. visionOS push delivery and
banner presentation still need on-device verification.

## Later increments

1. Write controls with named confirmations, enabled per environment
   only after that environment's own verification.
2. A first notification on a real device (the bridge can send once its Apple
   key is set; see `bridge/README.md`).
3. visionOS-specific UI polish (the visionOS target shares the
   SwiftUI sources today and compiles as-is).
