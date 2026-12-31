# Mission Control Bridge

The bridge is the Phase 0 connectivity proof between Hermes Mission Control
(the app) and the Hermes Kanban board on the Hermes host machine. It is a
single-file Python service (`bridge.py`, standard library only) that serves
the board read-only from `kanban.db` and exposes a small set of sanctioned
writes — the dispatcher nudge and the Phase 2 task controls — every one of
them executed through the supported Hermes CLI, never by writing the
database.

- **Source of truth:** this folder. The running copy is deployed on the
  host machine outside this repo and is kept in sync with `bridge.py` here
  (SHA-256 verified at sync time; see the S1-01 issue).
- **Default port:** 8791 (`BRIDGE_PORT` can change it)
- **Binds:** `127.0.0.1` and the host's tailnet IP only. Nothing else.
  All other local services (the local inference servers, the gateway
  webapp) bind loopback only and are not reachable through the bridge.

## Routes

| Method | Path | Auth | Behavior |
|---|---|---|---|
| GET | `/api/health` | **Public** (no token) | `200 {"ok": true, "service": "mission-control-bridge", "protocol_version": 1, "task_verbs": [...], "counts": {<status>: n, ...}}`. Counts are computed live from the board. `protocol_version` is the contract version (see **Protocol version**). `task_verbs` lists what this bridge can do to an existing task, so an app offers only the answers it understands. This public contract is deliberate (ADR 0002). |
| GET | `/api/board` | Token | `200 {"ok": true, "tasks": [...], "counts": {...}, "status_order": [...]}`. Tasks carry `id, title, status, assignee, tenant, created_at`, ordered by `created_at`. Statuses in order: `triage, todo, ready, running, blocked, review, done, archived`. |
| POST | `/api/dispatch` | Token | Runs the dispatcher (90 s timeout). An optional `Idempotency-Key` makes repeats safe for 10 minutes; the first keyed response says `"idempotent_replay": false`, a replay says `true`. A replay whose result is not yet available returns `409`. Missing keys keep the existing response and behavior. |
| POST | `/api/tasks` | Token | Phase 2 create (deliverable 15): body `{"title", "assignee", "tenant"?, "idempotency_key"}`. The idempotency key is **mandatory** — a create without one is `400`. Runs `hermes kanban create` with `--idempotency-key`; `201 {"ok": true, "task_id": ...}`. Replaying the same key returns `200` with the original task id and `"idempotent_replay": true` instead of creating a duplicate. |
| PUT | `/api/push/subscription` | Header token, or a device credential of either scope | Register or update a native notification preference record. Requires `device_token`, `platform` (`ios` or `visionos`), `topic`, all five boolean `preferences`, and boolean `show_task_names`; success is `{"registered": true, "sending": <bool>}`, where `sending` says whether this bridge is set up to send to Apple. `501` when the notification files are not installed. |
| DELETE | `/api/push/subscription` | Header token, or a device credential of either scope | Remove the native notification preference record identified by `device_token`, `platform`, and `topic`; succeeds idempotently with exactly `{"registered": false}`. |
| POST | `/api/tasks/<id>/comment` | Token | Body `{"text", "author"?}` → `hermes kanban comment`. `404` for an unknown id, `400` without text. |
| POST | `/api/tasks/<id>/block` | Token | Body `{"reason"}` → `hermes kanban block` (Hold). `404`/`400` as above. |
| POST | `/api/tasks/<id>/unblock` | Token | → `hermes kanban unblock` (Retry / approve-and-resume). `404` for an unknown id. |
| POST | `/api/tasks/<id>/assign` | Token | Body `{"assignee"}` → `hermes kanban assign` (`none` unassigns). `404`/`400` as above. |
| POST | `/api/tasks/<id>/archive` | Token | → `hermes kanban archive` (Withdraw). `404` for an unknown id. |
| POST | `/api/tasks/<id>/stop` | Token | **Stop** (deliverable 17): the composite for a *running* task, executed as ONE server-side sequence — `hermes kanban reclaim` (if reclaim does not confirm termination, the task's `worker_bound` pid is terminated via a host-side helper), then immediately `hermes kanban block <id> "stopped from Mission Control"` before the dispatcher's next tick can respawn the requeued task. Success is reported only after re-reading the task: status `blocked` and no new run beyond a `blocked`-outcome absorption record. The response carries the sequence's evidence under `"stop"` (`reclaim`, `termination`, `block`, `final_status`, `latest_run`); any step that fails or does not hold returns `ok: false` with the precise reason — a stop is never painted from board state alone. `404` for an unknown id; a task that is not running gets `ok: false` with the reason (use Hold/Withdraw for those states). |
| POST | `/api/tasks/<id>/approve` | Token | Answers a task that waits in `review`: optional body `{"text"}` is saved with `hermes kanban comment`, then `hermes kanban complete` finishes the task. `409` when the task is not in `review` (a blocked task is answered with a comment and `unblock`), and nothing is written. `404` for an unknown id. |
| POST | `/api/tasks/<id>/send-back` | Token | The other answer: body `{"text"}` (required) is saved as a comment, then `hermes kanban reopen-review` returns the task to the agent that did it. `400` without text; `404`/`409` as above. |

There is deliberately **no `/cancel` endpoint**: no cancel verb exists in
the Hermes kanban surface (deliverable 15). Hold is block, Withdraw is
archive, and neither is presented as cancellation; Stop is the composite
above, verified live in deliverable 17, and is labeled only as what it
does. Write responses follow the dispatch shape — `{"ok": <exit code == 0>, "task_id": ..., "output":
<last 400 chars>}` — with `400` for validation failures and `404` for
unknown task ids, after the usual `401` auth check. (Stop's response
carries its evidence object instead of `output`; see its row.)
| GET | `/api/task/<id>` | Token | Request Detail (S2-02): `200 {"ok": true, "task": {...full task row...}, "parents": [...ids], "children": [...ids], "comment_count": n, "run_count": n}`; `404` for an unknown id. |
| GET | `/api/task/<id>/runs` | Token | `200 {"ok": true, "runs": [...task_runs rows, newest first...]}`; `404` for an unknown id. |
| GET | `/api/task/<id>/events?limit=&before=` | Token | `200 {"ok": true, "events": [...newest first...], "next_before": <id or null>}`. `limit` defaults to 100 and is clamped to 1–500; `before` is an event-id cursor. JSON payloads are returned parsed; non-JSON payloads pass through as text. `404` for an unknown id. |
| GET | `/api/task/<id>/comments` | Token | `200 {"ok": true, "comments": [...oldest first...]}`; `404` for an unknown id. |
| GET | `/api/agents` | Token | `200 {"ok": true, "agents": [...]}`. Existing run counts and `last_active` remain; each profile with recorded runs also has `recent_task` (id and status only) and a state: `working`, `blocked`, or `idle`. Idle profiles include `idle_since`, equal to `last_active`. |
| any | anything else | Token (checked first) | `404 {"ok": false, "error": "not found"}` after auth; `401` before it. |

Agent state comes only from recorded runs and their task status: any running
run means `working`; otherwise a latest run whose task is blocked means
`blocked`; all other recorded profiles are `idle` with `idle_since` equal to
`last_active`. Profiles without run rows are not added.

The native notification route takes `X-Bridge-Token` or a paired device's
`X-Device-Credential` and rejects either in the URL. It checks authorization before reading the request body; malformed,
oversized, or invalid fields return `400`. Records live in the existing
bridge-owned push database, in a separate table from browser subscriptions and
the kanban database. The route never logs the device token. A record made
with a device credential carries that device's id, and is deleted once the
device's access is removed.

### Pairing core, device credentials, and claim/collect routes

`pairing.py` holds the pairing store, state machine, and payload format.
`bridge.py` opens an existing pairing store through
`PairingStore.open_existing` to authenticate `X-Device-Credential`
requests and to serve the two network pairing routes below. Initiation
(creating an offer) and approval or rejection stay host-side in
`pairing_cli.py`; the bridge exposes no offer, approve, reject, QR, or app
routes and leaves legacy authentication unchanged. Fixture tests include
`python3 bridge/pairing_probe.py`, `python3 bridge/device_auth_probe.py`,
`python3 bridge/pairing_routes_probe.py`, and
`python3 bridge/pairing_cli_probe.py`; `run_fixture_probe.py` runs them.

### Connect and manage phones on the bridge machine

Set `BRIDGE_PAIRING_DB` to the intended file location first. The folder that
contains it must already exist. From the bridge folder, the owner explicitly
runs `python pairing_cli.py init-store` on first use; that command creates
storage only at the configured location. The `pair`, `devices`, and `revoke`
commands never create storage. A missing, unreadable, corrupt, or folder
location produces a plain error and a repair instruction.

Run `python pairing_cli.py pair` in the owner's interactive terminal. The
command asks for the phone's HTTPS bridge address, creates one short-lived
request, and shows a QR code for that request in the terminal. The terminal
output uses ANSI black and bright-white backgrounds, two ASCII columns per QR
module, and a four-module quiet border. This avoids ambiguous-width Unicode
symbols and provides contrast on light and dark themes. The QR is shown only
for the conservative `xterm-256color`, `screen-256color`,
`tmux-256color`, or `rxvt-unicode-256color` `TERM` values, an
ASCII-compatible output encoding, and enough width and height for the full
image, preceding instructions, and final newline, with one spare column.
Other terminal types, including basic and monochrome terminals, get the typed
text instead. On Windows, an unset `TERM` is accepted only when the output
handle confirms processed output and virtual-terminal processing; an explicit
unsupported `TERM` still falls back to typed text. A failed QR write or
interrupt makes a best-effort display reset and fresh line before typed
fallback or cancellation text. An interrupt while generating the QR closes
the request before the command exits. The text is not written to a file or
log. The request expires after the core's default 120 seconds, and the
terminal states the remaining time in minutes or seconds.
Press Ctrl+C to cancel. If another request is still active, the command
refuses to start a second one; after an old request expires, starting again
marks it expired first. The pairing core has no matching confirmation phrase
or number, so the owner compares the phone label instead.

The command waits up to the request's expiry for the phone. It shows the
phone's label and asks for an exact `yes` to approve; empty or unclear answers
reject it. Approval allows the phone to view the board by default. A separate
exact `yes` is required before the phone can also make changes. Approval only
records the owner's choice; the phone completes its one-time collection over
the existing claim and collect routes.

Run `python pairing_cli.py devices` to show each phone's ID, label, abilities,
creation time, last-seen time, and whether access is connected or turned off.
Run `python pairing_cli.py revoke <device-id>` to show the label and confirm
before turning off access. Unknown IDs and phones already turned off produce
plain messages without a store change.

Network pairing routes (frozen contract):

- **`POST /api/pairing/claim`** — unauthenticated `application/json` body
  (at most 2,048 bytes, no `Transfer-Encoding`, no duplicate JSON keys, no
  query parameters, exactly one parsed `application/json` `Content-Type`,
  exactly one `Content-Length` containing ASCII digits after HTTP optional
  whitespace is removed (leading zeroes are allowed; the numeric value is
  bounded), and a 2-second total body-read deadline; incomplete bodies close
  the connection) with exact string fields `pairing_id`, `code`, and
  `device_label`. The URL must be the exact original origin-form route path (no
  semicolon parameters, fragment, or absolute-form URL). Runs the atomic
  `offered -> claimed` transition via `PairingStore.claim` (at most one
  winner under racing claims). On success returns `200` with
  `Cache-Control: no-store` and
  `{"ok": true, "pairing_id": "...", "claim_secret": "...", "state": "claimed"}`.
  No device credential or scope is returned. The pairing core does not
  generate a confirmation phrase or number, so none is returned here.
- **`POST /api/pairing/collect`** — unauthenticated `application/json` body
  (same 2,048-byte and framing rules, no query parameters) with exact
  string fields `pairing_id` and `claim_secret`. Runs the atomic one-time
  `approved -> collected` transition via `PairingStore.collect`, minting
  the 256-bit per-device credential in the same transaction and storing
  only its hash. On success returns `200` with `Cache-Control: no-store`
  and `{"ok": true, "device_id": "...", "credential": "...", "label": "...", "scope": "..."}`.
  A lost or repeated collect fails generically.
- **Generic refusals and availability:** structural body/framing errors,
  unknown/missing fields, wrong field types, and any query string or
  non-exact URL form return `400`. Refused claims and collects (wrong id or
  code, a plain-text label rejected by the pairing core, wrong claim
  secret, unapproved, rejected, expired, replayed, or unavailable/missing/
  corrupt store or missing `pairing.py`) return a generic `401`
  (`"pairing claim refused"` or `"pairing collect refused"`)
  with `Cache-Control: no-store`, without revealing which condition failed
  and without ever creating a store implicitly. Legacy or device auth
  headers never bypass pairing checks. Secrets and their lengths are never
  logged or echoed.
- **Rate limiting:** both pairing routes share a bounded in-memory
  sliding-window limiter storing only monotonic timestamps (capped at 256
  source addresses; live buckets are not evicted to admit new sources, so
  new sources are refused until a bucket expires; never stores codes, claim
  secrets, credentials, or pairing ids). Defaults are **20 requests per
  60 s per source** and **60 requests per 60 s globally** (configurable via
  `BRIDGE_PAIRING_RATE_WINDOW_SECONDS`, `BRIDGE_PAIRING_RATE_PER_SOURCE`,
  and `BRIDGE_PAIRING_RATE_GLOBAL`). Because Tailscale Serve proxies
  remote devices over loopback (`127.0.0.1`), multiple clients or retries
  share one source address; 20/60 s per source leaves comfortable room for
  a legitimate claim plus collect polling while bounding abuse. Exceeding
  the limit returns `429 {"ok": false, "error": "too many pairing requests"}`
  with `Retry-After` and `Cache-Control: no-store`.

How a pairing moves, in plain words:

1. **Offer.** The host creates an offer with a random pairing id and a
   one-time code (128 random bits). The store keeps only a hash of the
   code. An offer lasts 120 seconds by default, and that limit covers the
   whole pairing, not just the first step.
2. **Payload.** The offer can be written as `mc-pair:v1:<data>`. The data
   holds only the bridge's HTTPS address (given by the caller), the
   pairing id, the one-time code, the expiry time, and optional display
   labels. It has no place for the shared bridge token, a device
   credential, a permission level, or a state. Reading a payload refuses
   other versions, oversized or malformed data, addresses that are not
   HTTPS or that contain a user name or password, blank or missing
   fields, and any field it does not recognise. The address must be plain
   ASCII: `https://`, then a host name, a dotted-decimal IPv4 address, or
   a bracketed IPv6 address, an optional numeric port, and an optional
   path. Anything else in that position, such as an empty port, a port
   with a leading zero, a backslash, or an encoded or bracketed
   non-address, is refused. A host name whose last part is a number or a
   `0x` hex number (which some readers treat as an address) is refused.
   Each path segment must use standard URL path characters or valid
   two-digit `%` escapes; empty segments (other than a single trailing
   slash), `.` and `..` segments (plain or escaped), and escapes for
   control characters, `/`, `\`, or non-ASCII bytes are refused. Labels
   must be plain
   text: no control characters, invisible formatting or direction marks,
   line separators, or broken characters. The expiry must be a positive
   whole number no larger than 2^53 − 1.
3. **Claim.** A device presents the code with a short plain device name
   (up to 64 characters). Only one claim can win. The winner gets a claim
   secret once; the store keeps only its hash. A claim gives no access.
4. **Decision.** The host approves or rejects. Approval records what was
   granted: `read` by default, `controls` only when the host explicitly
   grants it. Nothing in the payload or the request can raise the level.
   Approval does not create a credential. Rejection ends the pairing.
5. **Collect.** The device presents its claim secret once. In the same
   store step that marks the pairing collected, the store creates a device
   record and a device credential (256 random bits). The credential is
   returned once and only its hash is stored. A second collect gets
   nothing. If the device loses that reply, it must pair again; there is
   no way to issue the same credential twice.

Codes, claim secrets, and credentials must be short ASCII tokens (22 to
128 characters). Anything else is refused before it is hashed or compared,
with the normal "nothing" result. Pairing and device ids are checked the
same way before the store is touched, and a malformed id or code gets the
normal "nothing" result even when the device name is also invalid. Device
names must be plain text. A stored hash that is not exactly 64 lowercase
hex characters never matches. The
store must be a file; an in-memory store is refused.

Expiry is checked at claim, at decision, and at collect, and an expired
pairing cannot be revived. Wrong codes and wrong claim secrets do not end
the pairing, so a stray attempt cannot block the real device. Revoking a
device marks it revoked and can be repeated safely. Lookups report a device
as unknown, active, or revoked and never hand back a stored hash. Codes,
claim secrets, and credentials never appear in the store, in error
messages, or in printed values. Every state change runs in one locked store
transaction with a conditional update, so racing claims or collects have at
most one winner. Every secret comparison uses `hmac.compare_digest`.

### Native notification planning core

`native_push_sender.py` is the planning layer: it decides what to send and
records what happened. It has no timer and makes no network call of its own;
`native_push_apns.py` (next section) supplies both. Its fixture probe is `python3 bridge/native_push_sender_probe.py`.

Construct `NativePushPlanner` with the existing `PUSH_DB` path and the
read-only kanban database path; it rejects identical resolved paths. It reads
registrations from the bridge-owned push database and accepts normalized
event records with an event id, kind, explicit agent id, task id, and only the
metadata needed to write a plain alert. Missing or malformed agent/task
identifiers produce no plan; the planner does not guess them. Worthy events
match the web notification rules: completed, blocked (including
approval-required), and terminal failed events. Retryable crashes and
lifecycle or heartbeat noise do not produce alerts.

On its first call, `plan_batch(events, current_head_event_id)` saves the current
event head as its cursor, so earlier activity is not sent as a backlog. It can
plan only event ids beyond that head. Later calls advance the same monotonic
cursor and keep a per-registration event record in the bridge-owned push
database. These records prevent planning the same event twice; they are not
evidence that a notification was delivered. Neither table touches the
read-only kanban database.

Each plan has the native app's top-level `agent_id`, `event_kind`, and
`task_id`, plus `aps.alert.title`, `aps.alert.body`, and
`aps.mutable-content: 1`. Task names stay out unless that registration opted
in. The serialized payload is capped at 3,000 bytes. Interruption is normal;
only an approval alert with that registration's separate time-sensitive
choice enabled uses the time-sensitive level. A planned item keeps its
destination separate from the serialized notification payload.

`NativePushDeliveryHandler(planner, transport)` handles one plan only when
explicitly called. The injected `transport.send(plan)` returns a
`TransportResult` with `success`, `transient_failure`, `dead_registration`, or
`permanent_failure`. The handler makes at most three immediate attempts in
that call, records each attempt and its final status in bridge-owned state,
and never saves the payload for a later retry. A repeated call returns the
saved status without invoking the transport again, including `in_progress` if
an earlier invocation stopped before recording its result. A dead registration
is removed from the registration table. The outcome table stores only a hashed
registration key, event id and kind, status, and attempt count. It never stores
device tokens or payload contents, and the handler does not log them.

Any injected transport must return promptly. A recorded `sent` status means
the transport reported success, not that a device displayed it.

### Sending notifications to Apple

`native_push_apns.py` watches the event spine from the running bridge and
sends what the planner picks. It is off, and says nothing, until these are set
in the environment the bridge starts from:

| Setting | What it is |
|---|---|
| `BRIDGE_APNS_KEY_FILE` | Path of the `.p8` notification key downloaded from the Apple developer site. Keep it outside the repository and readable only by the account that runs the bridge. |
| `BRIDGE_APNS_KEY_ID` | The key's 10-character ID. |
| `BRIDGE_APNS_TEAM_ID` | The developer team's 10-character ID. |
| `BRIDGE_APNS_SANDBOX` | `1` only for an app installed straight from Xcode. Leave it out for TestFlight and the App Store. |

It also needs two libraries on the host, in the Python that runs the bridge:

```text
python -m pip install "httpx[http2]" cryptography
```

At startup the log says `NOTIFICATIONS are on`, or `NOTIFICATIONS are off:`
with the one thing to fix. The bridge serves the board either way.

- The first start sends nothing for work that already happened. After the
  bridge has been off, only events from the last hour are sent.
- Each event is sent to each phone at most once. A phone that Apple reports as
  gone is forgotten; `BadDeviceToken` is logged instead, because one wrong
  `BRIDGE_APNS_SANDBOX` causes it for every phone.
- The log holds Apple's status and fixed reason word. It never holds a phone's
  token, a notification's text, or anything from the key.
- Titles use the app's agent names, so the name table is checked against the
  app's roster by `python3 bridge/native_push_apns_probe.py`.

Proven with a stand-in for Apple only. No notification has been sent to a real
phone yet.

For dispatch, `Idempotency-Key` must contain 1–128 letters, digits, periods,
underscores, tildes, or hyphens. The bridge checks authorization before
consulting replay records. It keeps keyed results in bridge-owned state for
10 minutes and removes expired records during keyed requests; it never writes
replay state to the kanban database.

## Auth model

- The bridge requires a non-empty `BRIDGE_TOKEN` from its environment. If it
  is unset or empty, every protected route refuses the request, even when the
  caller also sends an empty token.
- The shared token is accepted in the `X-Bridge-Token` header only, on every
  route. The query string is never consulted for it: a request whose only
  credential is `?token=` gets the same `401` as any other failure, and no
  handler work runs. The native push, spine, and Argon routes additionally
  answer `400` when a URL token is present, as before.
- There is no HTML page. `GET /` is not a route: `401` without a token, `404`
  with the shared token, `403` with a device credential. The Phase 0 spike
  page that used to live there was the only reason a token could travel in a
  URL, and both were removed together.
- A bad token keeps the existing `401 {"ok": false, "error": "unauthorized"}`
  response. The log records that an authentication failed and nothing about
  either token: no value and no length. Startup logs whether a token is
  configured, not how long it is.

### Retiring the shared token

The shared token is still the only credential for the browser push routes
and remains valid beside per-device credentials, so a leaked shared token
bypasses device revocation. It can be retired once nothing depends on it:

1. Every client pairs and uses a device credential (the native pairing
   scanner and the web app's pairing flow both need to ship).
2. The browser push routes accept a device credential; they are the last
   legacy-only routes.
3. The bridge gains a setting that refuses the shared token, the host turns
   it on, and the probe confirms the old token returns `401`.

Until then, if the shared token was ever opened in a URL (the removed spike
page required it), treat it as exposed and rotate it on the host.

## Protocol version

`GET /api/health` carries `protocol_version`, one integer. It lets a client
tell, before it authenticates, whether the bridge it reached speaks the
contract the client was built for; the bridge is copied to its host by hand,
so the app and the bridge can otherwise drift apart silently.

- The number rises by one whenever a change would break a client written for
  the previous value: a route or field removed, an accepted auth form
  dropped, a meaning changed. Additive changes leave it alone.
- Version `1` is the header-only contract described in this document.
- A bridge older than this change sends no `protocol_version`; a client
  should read that as "older than 1".
- The web and native apps read the number on every health check and compare
  it with the version they were built for (`SUPPORTED_BRIDGE_PROTOCOL` in
  `app/src/lib/bridge-protocol.ts`, `BridgeProtocolStatus.supportedVersion`
  in `ios/MissionControl/Models/BridgeProtocol.swift`). They warn and keep
  working; they do not refuse the connection:
  - same number: nothing is shown;
  - no number, or a lower one: "older software" notice, advising an update
    of the bridge;
  - a higher one: "newer software" notice, advising an update of the app.
- When this number is raised, raise the two client constants in the same
  change, or every client will show the "newer software" notice.
- **Device credentials (`X-Device-Credential`):** when `X-Device-Credential`
  is sent, it governs the request with no fallback to the legacy token, and
  any `token`, `credential`, or `device_credential` query parameter
  (case-insensitive) is refused with `400`. A device credential sent only in
  a query parameter never authenticates and never logs its length. Device
  credentials and their lengths are never logged or echoed.
- **Device store (`BRIDGE_PAIRING_DB`) and deployment:** `pairing.py` must
  be deployed beside `bridge.py` to enable device-credential auth. If
  `bridge.py` runs alone without `pairing.py`, it starts normally and keeps
  `GET /api/health` and legacy token auth working while every
  `X-Device-Credential` request fails closed with `401` (whether
  `BRIDGE_PAIRING_DB` is set or unset). When `pairing.py` is present, the
  bridge only checks credentials against the file named by
  `BRIDGE_PAIRING_DB`, opened in existing-file mode so no request can create
  a store implicitly; an unset, absent, unreadable, or corrupt store fails
  device auth closed with `401` while legacy auth and `GET /api/health` keep
  working.
- **Device scopes and route classes:** unknown, malformed, or revoked
  devices get `401`. Active `read` devices can call read routes and get
  `403` on control routes; active `controls` devices can call read and
  control routes. Both can set their own phone's notifications
  (`/api/push/subscription`); the browser push routes remain legacy-only
  (`403` for devices). Unknown paths on supported methods fail
  closed (`403`) before any handler runs, and unsupported HTTP methods (such
  as `PATCH`) fail closed (`501`) before any handler runs.
- **Mid-stream revocation:** open device-authenticated SSE streams
  (`/api/spine/stream`) recheck device status by `device_id` (never
  retaining the raw credential) on a bounded interval and before delivering
  events, closing immediately if the device is revoked, unknown, or the
  store becomes unreadable. Legacy SSE streams are unchanged.
- **Last-seen tracking:** authorized active device requests update
  `last_seen_at` on a best-effort basis with a bounded SQLite busy timeout
  (0.25 s) so a locked store cannot stall a valid request. If the store
  cannot be written (for example, a locked or read-only file), the valid
  request is still served and no credential is logged or echoed.
- `GET /api/health` and `OPTIONS` remain public.

## Request body limit

JSON write routes read at most 1,048,576 bytes (1 MiB). That leaves ample room
for long task and comment text plus JSON overhead, while rejecting unusually
large bodies. An over-limit, negative, or malformed `Content-Length` returns
the existing `400` invalid-body response without reading the body. If the
header is missing, the bridge treats the body as empty and the route applies
its usual field checks.

## CORS

Every response carries:

- `Access-Control-Allow-Origin: *`, unless an origin allowlist is configured
  (below)
- `Access-Control-Allow-Headers: X-Bridge-Token, X-Device-Credential, Content-Type, Last-Event-ID, Idempotency-Key`
- `Access-Control-Allow-Methods: GET, POST, OPTIONS`
- `Access-Control-Max-Age: 86400`

`OPTIONS` preflight returns `204` with an empty body.

Set `BRIDGE_ALLOWED_ORIGINS` to a comma-separated list of browser origins
(for example `https://app.example.com`) to replace the wildcard. The bridge
then sends `Vary: Origin` and names the caller's origin only when it is on
the list; a page from any other origin gets no allow header and its browser
will not let it read the response. Native apps are not browsers and are
unaffected.

Each entry must be a plain origin: scheme, host and optional port, with no
path. Anything else is ignored, and a list with no usable entry allows no
browser origin at all; it does not fall back to the wildcard. The header is
always written from the configured list, never copied from the request.

The wildcard is still the default, so existing deployments keep working.
With it, any web page that has learned a token can call a reachable bridge.
That is tolerable only while the service binds loopback + tailnet; a bridge
reachable more widely should set the allowlist to the origin the web app is
served from.

## Data contract

- Reads open `kanban.db` (`%LOCALAPPDATA%\hermes\kanban.db`) through a
  SQLite read-only URI (`mode=ro`). The bridge never writes to the database.
- Writes happen only through the supported Hermes CLI: `POST /api/dispatch`
  → `hermes kanban dispatch`, and the Phase 2 endpoints → the `create`,
  `comment`, `block`, `unblock`, `assign`, `archive`, `complete`, and
  `reopen-review` verbs. Every one of
  them, dispatch included, starts the Hermes executable directly with an
  argument list; no command line is ever handed to a shell. The executable
  is `BRIDGE_HERMES_BIN` when set, otherwise the first `hermes` on `PATH`,
  resolved to an absolute path. On Windows a `.cmd` or `.bat` file is
  refused, because Windows would run it through the command interpreter. The one read the write path performs is resolving
  an idempotency key to its task id, through the same read-only connection.
- Stop is the single exception to "CLI only", by design and only as a
  fallback: if `reclaim` does not confirm termination, the bridge
  terminates the one `worker_bound` pid attributed from the task's runs /
  events (deliverables 16/17 — never `runs.worker_pid`) through a
  host-side OS call (`taskkill` on Windows, signals on POSIX), then
  blocks via the CLI as usual. If no such pid is attributable, Stop
  returns `ok: false` rather than guessing. The database is never
  written by any path.
- There is no publish, delete, direct status-edit, or cancel route, by
  construction.

## Configuration

`settings.py` must be deployed beside `bridge.py` and `doctor.py`; both
import it to resolve their settings. A bridge copied without it prints
"Configuration error: settings.py must be deployed beside bridge.py." and
exits with code 2 instead of starting.

The bridge and its read-only doctor use one JSON settings file. By default,
the file is in the per-user home folder under
`.config/mission-control-bridge/bridge.json`. Set `BRIDGE_CONFIG_FILE` to
select a different file. If that setting is supplied, a missing or unreadable
file is an error; the bridge does not fall back to another file.

The file accepts only these settings:

| Setting | Meaning |
|---|---|
| `database_path` | Kanban database file. A relative value is resolved from the settings file's folder. |
| `port` | Whole number from 1 to 65535. |
| `identity` | Optional `id`, `name`, and `role` text labels. These labels describe an environment; they do not prove identity or grant access. |
| `extra_output_roots` | Optional list of extra output folders. Relative values are resolved from the settings file's folder. |

For each setting, its environment variable takes precedence over the file:
`BRIDGE_DB`, `BRIDGE_PORT`, `BRIDGE_ENV_ID`, `BRIDGE_ENV_NAME`,
`BRIDGE_ENV_ROLE`, and `BRIDGE_EXTRA_ROOTS`. Blank database, port, and
identity values act as unset values. An empty extra-roots value also acts as
unset: without a settings file, the existing default agent work areas remain;
with a settings file, its listed roots are used, or no extra roots are added
when the list is omitted.

Without a settings file, existing defaults and environment parsing remain in
place. The Windows database default keeps the bridge's existing Hermes data
layout; the default layout on macOS and Linux is unknown. Database discovery
checks that the selected item exists, is a file, and can be opened read-only.
Without a settings file, a non-numeric `BRIDGE_PORT` keeps the existing
fallback to 8791 and the doctor flags it. With a settings file, an invalid
non-empty port override is an explicit error.

The settings file cannot contain a token, pairing-store location, pairing
limits, extra bind address, push setting, or any other unsupported setting.
Malformed JSON, unknown settings, wrong types, and invalid configured values
stop bridge startup. The doctor reports the same configuration error. The
bridge still binds to loopback and only adds an extra address supplied through
`BRIDGE_TAILNET_IP`.

These values remain environment-only: `BRIDGE_TOKEN`, `BRIDGE_PAIRING_DB`,
`BRIDGE_TAILNET_IP`, `BRIDGE_LOG_ROOT`, `BRIDGE_WORKSPACES_ROOT`,
`BRIDGE_ATTACH_ROOT`, `BRIDGE_PUSH_DB`, `BRIDGE_VAPID_PUBLIC_KEY`,
`BRIDGE_APNS_KEY_FILE`, `BRIDGE_APNS_KEY_ID`, `BRIDGE_APNS_TEAM_ID`,
`BRIDGE_APNS_SANDBOX`,
`BRIDGE_SPINE_BUFFER`, `BRIDGE_SPINE_POLL_SECONDS`,
`BRIDGE_SPINE_HEARTBEAT_SECONDS`, `BRIDGE_SPINE_MAX_STREAMS`,
`BRIDGE_DEVICE_STREAM_RECHECK_SECONDS`, `BRIDGE_PAIRING_RATE_WINDOW_SECONDS`,
`BRIDGE_PAIRING_RATE_PER_SOURCE`, `BRIDGE_PAIRING_RATE_GLOBAL`,
`BRIDGE_PLUGINS_ROOT`, `BRIDGE_HERMES_BIN`, and `BRIDGE_ALLOWED_ORIGINS`.
`BRIDGE_CONFIG_FILE` selects the settings file;
`LOCALAPPDATA`, `USERPROFILE`, `HOME`, `HOMEDRIVE`, and `HOMEPATH` support
per-user defaults. `PATH`, `PATHEXT`, and
`NoDefaultCurrentDirectoryInExePath` support command lookup. These remain
environment-only too.

`BRIDGE_HERMES_BIN` is an optional full path to the Hermes executable. Unset,
the bridge uses the first `hermes` on `PATH`. A missing file, or a batch file
on Windows, makes write routes answer with an error instead of running
anything. `BRIDGE_ALLOWED_ORIGINS` is an optional comma-separated list of
browser origins allowed to call the bridge; unset, any origin is allowed (see
**CORS**).

The doctor reports the settings file path it used, or that none was found,
and whether a pairing store is configured. It does not print credentials,
hashes, or their lengths.

## Read-only setup check

Run `python3 doctor.py` to check the bridge setup. It does not start the
bridge, run the Hermes command, or change files. It checks the saved board
database in immutable read-only mode, so it does not create a database or
WAL sidecar. It reads the main database file and does not include changes
that are still only in a WAL file; run it after those changes have been
checkpointed.

The doctor follows the bridge's existing `%LOCALAPPDATA%`-based database
default. That is Windows-specific; the default location on other systems is
unknown. Set `BRIDGE_DB` to the existing database location there.

The doctor requires Python 3.8 or newer. Other required checks are an
existing readable board database with the tables the bridge uses, the Hermes
command available to the bridge, a set `BRIDGE_TOKEN`, and a valid port. A
missing token means every protected route refuses requests. The doctor never
prints the token or its length. A missing Hermes command means bridge
controls cannot run.

Missing environment labels and missing optional folders are advisory: the
board can still be checked, but controls cannot be enabled without all three
identity labels, and missing folders can make optional output files
unavailable. The local health check is advisory because the bridge may not
be running yet. Use `python3 doctor.py --skip-port-check` to skip that check;
then the doctor makes no network connection. Without that flag, it checks
only the loopback `/api/health` address with a short timeout.

Each line says `OK` or `needs attention`; attention lines give a next step.
The command returns 0 only when all required checks pass; advisory findings
do not change the exit code. It does not print configured paths, database
contents, or identity values.

## Deployment & recovery

- Files to copy to the host together: `bridge.py` and `settings.py` (both
  required), `pairing.py` (needed for device-credential auth and pairing),
  `doctor.py` (the read-only setup check), and `native_push_sender.py` with
  `native_push_apns.py` (phone notifications).
- `deploy-bridge.ps1` does the copy. Run it on the host from a checkout of
  this repository:

  ```text
  powershell -ExecutionPolicy Bypass -File bridge\deploy-bridge.ps1 -Restart -TaskName KodaBridge
  ```

  It stops before copying anything if a file is missing or does not compile,
  or if `hermes` is missing or is a `.cmd`/`.bat` file. Otherwise it backs up
  the current files under `backup\<date-time>` in the bridge folder, copies
  the six files, confirms each by checksum, runs `doctor.py`, restarts the
  scheduled task that runs `run-bridge.ps1`, and confirms that
  `/api/health` reports the expected `protocol_version`. Add `-RotateToken`
  to replace the shared token: the new token goes to the `BRIDGE_TOKEN` user
  variable and the clipboard (it is never printed), and the launcher is
  replaced with the repository copy, which reads the token from that
  variable. Every client that used the old token needs the new one.
  `-TaskName` names the scheduled task that runs the bridge; without it the
  script looks for one task whose action mentions `run-bridge` or the bridge
  folder.
  First used on the host on December 18, 2026 (Windows PowerShell 5.1): the
  copy, backup and doctor steps worked. Three faults found there are fixed
  (a compile check that failed falsely under 5.1, the script's own folder
  not found when started with a relative path, and the task search missing
  a task that starts the bridge through a launcher). The fixed restart
  search and `-RotateToken` have not been run on the host yet.
- Started on the host machine by a launcher script (`run-bridge.ps1`),
  which runs the `bridge.py` beside it and logs start and exit to
  `bridge-run.log` in the same folder. It logs nothing about the token.
- Remote access from the mobile client is via **Tailscale Serve**, which
  publishes an HTTPS endpoint on the host's tailnet forwarding to
  `127.0.0.1:8791`.
- To restart: restart the launcher on the host, then verify
  `GET http://127.0.0.1:8791/api/health` returns `ok: true`.

## Contract tests

`contract_probe.py` (S1-05a, extended in S2-02 and for the Phase 2 write
endpoints) asserts the contract — public health, 401/200 board auth
behavior, CORS preflight, dispatch auth, 404 handling, the Request Detail
+ Agents endpoint shapes, and (with `BRIDGE_PROBE_WRITES=1`) the write
endpoints: per-endpoint anonymous 401s, create body validation, the
idempotent-create replay, and CLI-driven state visible on the board. It
exits non-zero on any drift:

For a live, read-only contract check, pass the bridge's HTTPS base URL
explicitly:

```text
BRIDGE_TOKEN=<token> python3 contract_probe.py <HTTPS-base-URL>
```

There is no HTTP default. The probe refuses configured-token checks over
HTTP, including loopback, and it does not follow redirects. It never puts a
configured token in a URL. Use the local fixture runner below for local
contract proof; its synthetic token and query-token/raw-wire checks stay
inside the throwaway fixture.

The write probes mutate the board, so they are gated behind
`BRIDGE_PROBE_WRITES=1` and must only run against a fixture bridge.
`run_fixture_probe.py` builds that fixture — a throwaway `kanban.db`
plus a stub `hermes` CLI implementing the kanban verbs with their
documented state semantics (including reclaim's requeue and a
dispatcher tick that respawns requeued tasks) — runs the real bridge
against it, and runs the full probe, including the composite Stop and
native notification registration: one POST ends blocked with no new run
and survives a dispatcher tick that respawns a merely-reclaimed control
task; notification checks use a separate temporary push store. It proves
the bridge's HTTP contract and CLI invocation; it does not prove the
installed Hermes build's CLI accepts exactly these flags, nor that
real dispatcher-tick timing matches the spike's — those verifications
belong to deployment on the Hermes host. The same command also runs the
read-only doctor fixtures, including missing database and setup checks:

```text
python3 run_fixture_probe.py
```

## Event spine (Argon Phase 0)

An ordered, resumable stream over the store's **native** audit table.
Discovery (read-only store study, December 2026) found `task_events`
with `id INTEGER PRIMARY KEY AUTOINCREMENT` — durable, monotonic, never
reused within the life of that database — so the spine's `seq` **is**
that id. No bridge-minted sequence or state file exists; a bridge restart
resumes from the store itself, including events written while it was
down. The store offers no change notification, so one bridge thread polls
it read-only for `id > head` (default every 0.5 s): delivery latency is
bounded by the poll interval, ordering is the store's own.

Routes (all `X-Bridge-Token` **header only** — a token in the URL is
refused with `400`, because a stream URL is long-lived and gets logged
and copied; older routes keep their existing auth forms):

| Method | Path | Behavior |
|---|---|---|
| GET | `/api/spine/snapshot` | Board + agents + `seq` read in **one** store transaction, plus `stream_id`, `oldest_seq`, `head_seq`, `buffer`. Applying every event with a greater `seq` converges on the live board. |
| GET | `/api/spine/events?after=&limit=&stream_id=` | Catch-up page from the retained ring: `events`, `next_after`, `has_more`, and the bounds. `limit` defaults to 500, clamped 1–1000. |
| GET | `/api/spine/stream` | Server-Sent Events. Cursor from the `Last-Event-ID` header (wins) or `?after=`; with neither, live-only from the head. Sends a `hello` event with the bounds, then `kanban` events each carrying `id: <seq>`, with `: heartbeat <seq>` comments when idle (default 15 s). |

Event shape: `{seq, stream_id, kind, task_id, run_id, created_at,
payload, task}` where `task` is the owning task's board row **as observed
when the bridge first saw the event** (`null` when the row is gone).
Applying an event is an idempotent upsert — or removal when `task` is
null — so replaying an applied `seq` changes nothing. `seq` values are
strictly increasing but clients must not assume `+1` contiguity; resume
is "everything greater than my cursor", never arithmetic.

Bounds and honesty:

- Retention is a bounded in-memory ring (default 5,000 events,
  `BRIDGE_SPINE_BUFFER`), deliberately: a cursor older than the ring, a
  cursor ahead of the log, or a mismatched `stream_id` gets
  `409 {"error": "snapshot_required", ...}` — never a silent partial
  replay. If the ring laps a slow live stream, the stream sends a
  `snapshot_required` event and closes.
- `stream_id` is derived from the log's first row: stable across bridge
  restarts, different if the database is ever replaced (when `seq` alone
  would silently mean something else). Clients should send it back.
- Concurrent streams are capped (`BRIDGE_SPINE_MAX_STREAMS`, default 16;
  beyond it `503`), and a socket write timeout drops a client that stops
  reading. A disconnected client is noticed by the next heartbeat write.
- **Scope is only what the store records in `task_events`.** There is no
  agents table (agent state is derived from tasks and runs), no task
  `updated_at`, comments are not one-to-one with `commented` events,
  attachments are schema-only, and document/output files on disk can
  change with no store record at all. The spine therefore guarantees the
  board; comments, run detail, and outputs still reconcile through their
  existing routes, and a snapshot is the recovery path for everything
  outside the event log. Heartbeat-class events are streamed unfiltered
  (they are most of the log); clients filter for display.

Configuration: `BRIDGE_SPINE_BUFFER`, `BRIDGE_SPINE_POLL_SECONDS`,
`BRIDGE_SPINE_HEARTBEAT_SECONDS`, `BRIDGE_SPINE_MAX_STREAMS` (all clamped,
all optional). Acceptance: `python3 spine_probe.py` — a fixture store
with the live `task_events` schema, proving header-only auth, snapshot,
ordered SSE with heartbeats and the stream cap, disconnect/reconnect
resume with no loss or duplicates, a bridge restart mid-stream, snapshot
+ events reconstructing `GET /api/board` exactly, and explicit
`snapshot_required` at every dishonest cursor.

## Derived pressure, provenance, add-ons (Argon Phase 1/2 data)

Header-only auth, like the spine. Read-only; existing routes unchanged.

| Method | Path | Behavior |
|---|---|---|
| GET | `/api/pressure` | Derived counters per task and agent profile from one read transaction over tasks/runs/events: time-in-state, event counts, runs/outcomes, re-spawns, failure/block counters, active-run heartbeat age — with an explicit `basis`. **No scalar score** and no tool-error/turn/token/thermal telemetry: the kanban store has no such fields, and the bridge does not read the agent's undocumented session store. Intervals the event log cannot name accumulate under `unknown`; each task reports whether the reconstructed status still matches its row. |
| GET | `/api/task/:id/outputs/:output_id/provenance` | Record-level provenance: every run that recorded the same path (across tasks), origin, last recorder (not proven writer), contributors, and SHA-256 of the bytes as they are now when the file is inside the allowed roots and under the hash cap. Confidence is `verified` only for text held in the store, `partial` for mutable files, `external` outside the roots (not read). No filesystem path and no span-level provenance — no such record exists. |
| GET | `/api/addons` | Plugins the installer's own metadata marks official-tier and that are present on disk, with manifest name/kind/version. `enabled`/`configured` are `null`: the only source is the agent config, which also holds secrets and which the bridge does not parse. No installer metadata means an honest empty `unknown`, never a hardcoded catalogue. `BRIDGE_PLUGINS_ROOT` overrides the plugins directory for fixtures. |

Queued directives and a plan-only fork are deliberately **not** endpoints:
no verified mechanism binds or verifies a running worker's compliance (a
kanban comment is read by a re-spawned worker, which is delivery at the
next spawn at best, not an active or violated constraint), and none
hard-blocks a local worker's write tools. A stub that looked like either
would be a fake control. Acceptance: `python3 argon12_probe.py`.
