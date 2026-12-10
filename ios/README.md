# Mission Control — native iOS client

The native iOS client for Hermes Mission Control, built against the
same bridge contract as the web client. iPhone first; a visionOS
target is planned on the same codebase.

- **Bundle id:** `com.hybridcloudworks.missioncontrol`
- **Target:** iOS 17+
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
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ios.yml`) runs the same generation, an
unsigned simulator build, and the unit tests on a macOS runner for
every change under `ios/`.

## Later increments

1. Write controls with named confirmations, enabled per environment
   only after that environment's own verification.
2. Request detail, outputs, and notifications — including native
   push via APNs.
3. Signing and TestFlight distribution.
4. visionOS target.
