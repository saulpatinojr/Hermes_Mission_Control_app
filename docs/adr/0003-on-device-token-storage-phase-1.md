# 0003. Phase 1 stores the bridge token on-device, entered by the user

- **Status:** Accepted
- **Date:** 2026-12-08
- **Owners:** Delivery lead (Koda), project owner (approver)
- **Issue:** #21 (S1-07)

## Context

The Mission Control app needs the bridge token to read the board in
Desktop mode. Phase 1 constraints: a PWA (no native keychain access), a
single user, a single phone, and a token whose blast radius is
read-only board access plus a dispatcher nudge, reachable only inside
the host's tailnet. The app was verified end-to-end with the owner
entering the token into the app's token field (V-01, 2026-12-08).

## Decision

For Phase 1, the bridge token is entered by the user in the app and
stored on-device by the app (browser/PWA storage on the phone). No token is
baked into the app bundle, served by Replit, written to this repo, or
held by any cloud service. The token travels only in the
`X-Bridge-Token` header over the Tailscale Serve HTTPS endpoint.

## Alternatives considered

| Alternative | Benefits | Drawbacks | Reason not selected |
| --- | --- | --- | --- |
| Bake the token into the published app | Zero setup | The published bundle is a credential leak; rotation means republishing | Rejected outright |
| Fetch the token from a cloud config service | Central rotation | Adds a service that holds a credential, for one user and one phone | Disproportionate; contradicts "keys stay on host" (discovery spec §14) |
| No storage — type the token every session | Nothing at rest on the phone | Unusable in practice; invites writing it down somewhere worse | Rejected on usability evidence from V-01 |

## Consequences

- Losing the phone means revoking/rotating the token (procedure designed
  in `docs/bridge-security-hardening-design.md`, S1-04); per-device
  tokens under D-02 will shrink this to revoking one device's entry.
- Demo mode never touches the token path: MockAdapter data is local and
  labeled.
- Phase 5 (native evaluation) revisits storage — a native build should
  move the token to the platform keychain.

## Validation

Owner: Koda. Evidence: V-01 in-app Desktop-mode session verified by the
project owner on a phone, 2026-12-08; bridge logs show no auth failures
after correct entry.

## Rollback or revisit trigger

Phase 5 native evaluation, a second user/device, or approval of the
S1-04 per-device token design (D-02) reopens this decision.
