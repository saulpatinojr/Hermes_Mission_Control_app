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

## Later increments

1. Write controls with named confirmations, enabled per environment
   only after that environment's own verification.
2. Request detail, outputs, and notifications — including native
   push via APNs.
3. Signing and TestFlight distribution.
4. visionOS-specific UI polish (the visionOS target shares the
   SwiftUI sources today and compiles as-is).
