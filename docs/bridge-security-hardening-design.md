# Bridge Security Hardening — Design (S1-04)

**Project Hermes · Sprint 1 · Issue #16 · December 8, 2026**
**Status: DESIGN ONLY.** Implementation changes a security boundary and is
gated by decision **D-02** (project owner). Nothing in this document is
in effect until the project owner approves it. Requirement refs: R-11 (bridge auth), R-12
(credential handling), R-36 (repo hygiene). Source contract: `bridge/README.md`
(S1-01, verified live by the S1-05a contract probe).

> **Update, December 16, 2026.** Parts of this design are now implemented in
> the repository's bridge (not yet deployed to the host): header-only auth on
> every route (§3.2), removal of the spike page and of `?token=` (§3.3),
> failure logs with no token lengths, the Hermes command started without a
> shell, an optional origin allowlist (`BRIDGE_ALLOWED_ORIGINS`, revisiting
> §3.6), and a `protocol_version` in `/api/health`. Per-device credentials
> arrived separately through the pairing work rather than the token table in
> §3.1. `bridge/README.md` is the current contract; §1 below describes the
> state before these changes.

## 1. Current state (VERIFIED, Dec 8 2026)

- One shared token for all clients, supplied to the bridge process as the
  `BRIDGE_TOKEN` environment variable; never stored in the repo.
- Accepted auth forms, in precedence order: `?token=` query parameter, then
  the `X-Bridge-Token` header. The Mission Control app uses the header only;
  the query form exists for the Phase 0 spike page served at `GET /`.
- `GET /api/health` is public by design (see ADR 0002). Every other route
  returns 401 before any routing when auth fails; failures log token
  *lengths* only, never values.
- The bridge binds `127.0.0.1` + the host's tailnet IP only, and is
  published to the mobile client exclusively through a Tailscale Serve
  HTTPS endpoint on the host's tailnet (→ `127.0.0.1:8791`). There is no
  public-internet listener.
- CORS is wildcard (`Access-Control-Allow-Origin: *`) on every response —
  acceptable today only because of the bind + token combination above.
- Known weakness carried from S1-01: the deployed host's *production*
  `run-bridge.ps1` embeds the token as a literal (the repo copy reads it
  from the user environment variable and fails closed). The token
  therefore exists in one plaintext script on the host.

## 2. Threat model (proportionate)

The bridge can read the full kanban board (task titles, assignees, tenants)
and trigger a dispatcher nudge. It cannot edit, delete, or publish anything.
Realistic threats, in order:

1. **Token leakage** — the shared token appears in a screenshot, a browser
   history (query form), a log, or the plaintext production script. One leak
   compromises every client at once, and rotation today means touching the
   server script and every client.
2. **A second device joins** — Phase 4 (multiple environments) and any
   second phone/tablet multiply the shared-token problem.
3. **Tailnet membership change** — anyone added to the tailnet who learns
   the token (or the public health route's existence) gains board read
   access; the token is the only barrier inside the tailnet.
4. **Query-string exposure** — `?token=` values land in browser history,
   Tailscale Serve logs, and any screenshot of the spike page.

Out of scope: internet-facing attackers (no public listener), Hermes
internals (the bridge writes only through the supported CLI), and the
dashboard session token (the bridge does not hold one).

## 3. Design

### 3.1 Per-device tokens

- The bridge holds a **token table**: a JSON file beside `bridge.py` on the
  host (never in the repo), e.g. `bridge-tokens.json`:

  ```json
  {
    "tokens": [
      {"id": "phone-1", "label": "Primary phone", "sha256": "<hex>",
       "created": "2026-12-08", "revoked": false},
      {"id": "spike-page", "label": "Phase 0 spike page", "sha256": "<hex>",
       "created": "2026-12-08", "revoked": false}
    ]
  }
  ```

- Only **SHA-256 hashes** are stored server-side; the plaintext token exists
  only on the device that uses it. Comparison is constant-time
  (`hmac.compare_digest` on the presented token's hash).
- Revoking a device = set `revoked: true` and restart the bridge (or SIGHUP
  equivalent — on Windows, restart via its launcher; restart is seconds
  and already the documented recovery path).
- The legacy shared token remains valid during migration (§5) and is then
  revoked like any other entry.
- Audit: auth failures already log lengths; extend the log line with the
  matched token `id` on success at debug level only — no, keep it simple:
  log the token `id` on every authenticated request (ids are not secrets).

### 3.2 Header-only auth for the API

- `/api/*` routes accept **only** the `X-Bridge-Token` header. A request
  presenting the token via `?token=` to an API route returns 401 (same body
  as any auth failure — no oracle about which form was wrong).
- The query form survives, if at all, only on the spike page route (§3.3).
- The contract probe (S1-05a) gains one assertion: board with `?token=`
  only → 401. This is a deliberate contract change; the probe and
  `bridge/README.md` update in the same commit as the code.

### 3.3 Fate of the spike page and of `?token=`

Recommendation: **remove the spike page** (`GET /`) in the same change.
Phase 1 is accepted (D-03, Dec 8 2026) and the real app has superseded it;
the page is the only reason the query form exists. Removing both together
closes threat 4 entirely and shrinks the bridge's surface to the API only.
If the project owner prefers to keep the page as a diagnostic, the fallback is: page
keeps working, but its embedded script switches to header auth with the
token held in the page's own per-device entry (`spike-page`), and `?token=`
is removed everywhere.

### 3.4 Rotation procedure

1. Generate a new token for the device (`python -c "import secrets;
   print(secrets.token_urlsafe(32))"` on the host).
2. Add its hash to `bridge-tokens.json` as a new entry (old entry untouched).
3. Restart the bridge via its launcher; verify `/api/health` + one
   authenticated board read with the **new** token.
4. Enter the new token on the device; verify in-app.
5. Mark the old entry `revoked: true`; restart; verify the old token now
   returns 401.
Rotation is therefore zero-downtime and per-device. Recommended cadence:
on any suspected leak, on device replacement, and at least every 180 days
(aligned with the existing credential-rotation records).

### 3.5 Production script fix

Independent of D-02's other elements and recommended regardless: change the
host's production `run-bridge.ps1` to read `BRIDGE_TOKEN` from the user
environment variable exactly like the repo copy, so no plaintext token
sits in a script. (This changes the host's startup script — listed here
for the project owner's approval as part of D-02; it is *not* done by
this design.)

### 3.6 CORS

With header-only auth and per-device tokens, the wildcard origin is no
longer load-bearing for security (a cross-origin page cannot read responses
without the token, and browsers will not send the custom header cross-origin
without a preflight the bridge controls). Keep `*` for Phase 2 simplicity;
revisit if a browser-based client beyond the app appears. No change
proposed now — recorded so the decision is explicit, not accidental.

## 4. What does NOT change

- `/api/health` stays public (ADR 0002): it returns counts only, no titles.
- Binds stay loopback + tailnet; Tailscale Serve stays the only phone path.
- The bridge keeps exactly one write (dispatcher nudge via the supported
  CLI). No new routes are proposed by this design.
- No token, hash of a live token, or credential material goes into the repo.

## 5. Migration plan (once D-02 is approved)

1. Land bridge code: token-table loading, header-only API auth, spike-page
   removal (or fallback), contract-probe assertion added. Repo first,
   hash-verified sync to the host per S1-01 procedure.
2. Create `bridge-tokens.json` on the host with one entry per current
   client plus the legacy shared token (as a normal entry, marked for
   retirement).
3. Restart, run the contract probe green (now 7 groups).
4. The device owner re-enters the per-device token on the phone (the only
   step needing the owner; ~1 minute, same field as V-01).
5. Revoke the legacy entry; re-run the probe; close #16 with evidence.

## 6. Implementation estimate

- Bridge code: ~60 lines changed in `bridge.py` (stdlib only), +1 probe
  assertion, README rewrite of the auth section. Half a day including
  verification.
- Host work: token-table creation + script fix (§3.5) + two restarts.
  ~30 minutes, plus the owner's 1-minute phone step.
- Risk: low. Rollback = restore the previous `bridge.py` (hash-pinned in
  the repo) and the shared-token env var; the app still holds a token that
  the legacy path accepts during migration.

## 7. Decision asked (D-02)

Approve §3.1–§3.5 as one package (recommended), or approve with the
spike-page fallback in §3.3, or defer. Implementation does not start
without this decision — it is a security-boundary change.
