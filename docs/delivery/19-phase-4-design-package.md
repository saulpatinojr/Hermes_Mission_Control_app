# 19 — Phase 4 Design + Discovery Package (Multiple Environments)

**Project Hermes · Phase 4 · December 2026**
**Status: DESIGN — no Phase 4 capability is implemented by this document.**
**Track A outcome (Dec 9, 2026): the bridge leg below is BUILT,
DEPLOYED, and LIVE-VERIFIED — see §5 Track A.**
**Track B outcome (Dec 9, 2026): the app leg below is BUILT and
repo/CI-verified — see §5 Track B. The app now holds a registry of
environments instead of one Desktop connection; Track C
(per-environment verification + enablement) remains as designed,
and the app leg stays IMPLEMENTED BUT UNVERIFIED until the owner's
in-app check.**
**Gate note:** Phase 4 (Multiple Environments) was authorized by the
project owner on Dec 9, 2026. This package is the phase's first work
package, in the pattern of the Phase 2 design package (deliverable 15)
and the Phase 3 design package (deliverable 18): a verified inventory
of what exists, designs built only on verified mechanisms, and
unknowns marked UNKNOWN or UNSUPPORTED — never assumed.

## Purpose

Phase 4 covers one requirement from the traceability matrix
(deliverable 02), plus its attached discovery item:

- **R-17** — multiple environments: the local host + additional hosts
  + optional cloud, with selection and per-environment health.
  Acceptance: saved profiles for ≥2 environments; switching works.
  Today exactly one live environment exists and the app holds exactly
  one Desktop connection (see §1).
- **R-18** (discovery) — a Hermes Cloud adapter via an official API,
  if one exists. No official cloud API has been verified at any point
  in this project; every cloud item remains UNKNOWN (§2).

Design inputs: the Phase 2 design (deliverable 15 — the write-control
surface and its honesty rules), the Phase 3 design (deliverable 18 —
capability enablement discipline, on-device state), and the decided
credential model (D-02: one token per bridge, held in the bridge
host's environment, private-network binds only).

## 1. Single-environment assumptions — verified inventory

Evidence classes: **source** = verified in the code cited; **live** =
exercised against the running system; **docs/register** = the
project's own decision and requirements records. File citations are
to the app repository at its current head and to the bridge source
in the same repository (`bridge/`), which is hash-verified identical
to the running bridge implementation.

### 1.1 App side

| # | Assumption | Where (source) | Consequence for Phase 4 |
|---|---|---|---|
| 1 | Exactly one connection record exists: a single `{bridgeUrl, token}` object under one device-storage key (`hermes.desktop.connection.v1`), loaded and saved whole (`loadDesktopConnectionConfig` / `saveDesktopConnectionConfig`) | `app/src/lib/desktop-adapter.ts` | Saving a second connection overwrites the first. The registry (§3.1) replaces this record; migration (§4) converts it |
| 2 | The data source is a binary: `demo \| desktop`, persisted under `hermes.data-source.v1`. The app constructs exactly one adapter — a fresh `DesktopAdapter` from the single config, or the module-singleton mock adapter — and one workspace binds to it | `app/src/App.tsx` (`useMemo` adapter construction; `readDataSource`) | "Which environment" and "demo vs live" are currently the same question. Phase 4 separates them (§3.2) |
| 3 | Capability flags are a module-level constant in the Desktop adapter — one flag set for "the bridge", identical for any URL it is pointed at. (The mock adapter carries its own constant, so flags today vary by adapter *kind*, never by connection) | `app/src/lib/desktop-adapter.ts` (`capabilities`); `app/src/lib/mock-adapter.ts` | Enablement evidence from Phases 2–3 (each flag flipped only after its bridge leg verified) is implicitly attached to the one known bridge. A second environment would silently inherit flags it never earned (§3.4) |
| 4 | The notifications unread cursor is a single device-global value: one storage key (`hermes.desktop.notifications.v1`) holding one numeric event-id cursor, compared against event ids from the board-level events feed | `app/src/lib/notifications.ts`; consumed in `app/src/App.tsx` (`useWorkspace`) | Event ids are assigned by one store's event table; they are only comparable within that store. Point the app at a second board and the shared cursor silently suppresses unread counts (cursor ahead of the new board's ids) or floods them (cursor behind). Per-environment cursors are mandatory (§3.5) |
| 5 | The cached board is keyed by bridge base URL (`hermes.desktop.board.v1:<url>`) — the one place the code already anticipates more than one connection. But any connection-config save clears **all** board caches, whatever URL they belong to | `app/src/lib/desktop-adapter.ts` (`cacheKeyFor`, `clearDesktopBoardCache`); `app/src/App.tsx` (`saveConnectionConfig`) | The per-URL cache key is the correct seed for per-environment caches (§3.5); the clear-everything behavior must become per-environment |
| 6 | The environment the app reports has no identity: the shared type's `deployment` field is returned as the constant `'desktop'` by both adapters, and there is no name or id field anywhere in the environment/health types. The shell header renders only connection state (LIVE / CACHED / OFFLINE) and fetch time | `app/src/lib/hermes-types.ts` (`HermesEnvironment`, `HermesHealth`); `app/src/lib/desktop-adapter.ts` (`getEnvironment`); `app/src/App.tsx` (Shell header) | The user cannot tell *which* board they are looking at — tolerable with one board, and the central Phase 4 risk with two (§3.6) |
| 7 | Workspace feed caches (events, outputs) are held per adapter *instance*; any config edit builds a new instance and drops them. Background refresh (30 s polling) exists only for the single desktop source | `app/src/App.tsx` (`useWorkspace`, poll effect) | Instance-per-environment (§3.3) preserves this model unchanged; polling stays an active-environment behavior in v1 (§3.3) |
| 8 | Settings is a single form: one URL field, one token field; saving stores the config and switches the source to desktop | `app/src/App.tsx` (`SettingsPage`) | Becomes the registry management surface (§3.7) |
| 9 | Write controls receive the workspace's adapter when it is a `DesktopAdapter`, else null — writes implicitly target whatever the single config points at. Confirmation dialogs name the task, never the environment | `app/src/App.tsx`; `app/src/components/desktop-phase-two-controls.tsx` | With Phase 2 controls live (Hold, Stop, Withdraw, reassign, create), a silent repoint is a wrong-board action risk. Confirmations must name the environment (§3.6) |
| 10 | Tasks carry a `tenant` field *within* one board (the board serves multiple tenants from one store) | `app/src/lib/desktop-adapter.ts` (`mapBridgeTask`); bridge `board()` | Tenancy subdivides one environment; it is **not** an environment concept and the registry must not reuse it. Two environments = two stores, two bridges |

### 1.2 Bridge side

| # | Assumption | Where (source) | Consequence |
|---|---|---|---|
| 11 | One process serves one store: the database path comes from one environment variable (`BRIDGE_DB`, defaulting to the host's kanban store) and the listen port is a code constant (8791), not configurable | `bridge/bridge.py` (module constants; `__main__` binds loopback + the optional private-network address from `BRIDGE_TAILNET_IP`) | A second environment is a second bridge process on its own host — no bridge multi-tenancy is needed or designed. The constant port also blocks running a same-host fixture bridge on a second port for tests (§5, Track A) |
| 12 | One credential: a single token from the bridge host's environment (`BRIDGE_TOKEN`), checked per request (header form is the app's traffic) | `bridge/bridge.py` (`_auth`); launcher `bridge/run-bridge.ps1` | This *is* the D-02 model, and it is already per-bridge by construction. Phase 4 preserves it exactly: one token per environment, each held on its own host and on the device (§3.8) |
| 13 | The health endpoint is public and identity-free: `GET /api/health` returns `{ok, service: "mission-control-bridge", counts}` — byte-for-byte the same shape from any bridge, with no name, role, id, or version | `bridge/bridge.py` (`do_GET`, health branch); consumed by `getHealth` in the adapter | Two bridges are indistinguishable at the protocol level; the app cannot verify it is talking to the environment the user selected. This is the one bridge change Phase 4 needs (§3.6) |
| 14 | The bridge's built-in board page (`GET /`) renders the same single board with no environment label | `bridge/bridge.py` (page route) | The host-side page gets the same identity label as the health payload (§3.6), so the two surfaces can never disagree about which board they show |

**Headline finding:** the single-environment assumption is not a
scattered set of accidents — it is one coherent shape repeated at
every layer: one config record, one adapter, one flag set, one
cursor, one identity-free health payload. The exception is the
board cache, which is already keyed per connection URL. Phase 4 is
therefore a registry-and-identity change, not a rewrite: the
adapter, the bridge contract, and the store all stay as they are.

## 2. Environment candidates

| Candidate | What it is | Evidence | Verdict |
|---|---|---|---|
| The current live environment | One agent host running the full local stack (gateway, dispatcher, kanban store, bridge), in daily use; the board the app has connected to since Phase 1 | live (V-01 in-app verification; Phases 2–3 built and verified against it) | **VERIFIED** — the registry's first entry (§4) and the reference implementation of the bridge contract |
| A second local environment | A second, always-on local host designated as the next environment and the planned permanent home for the bridge; its preparation (rebuild from a reviewed backup) is gated on the owner's backup review (decision D-05) | register (D-05 — review outstanding; the rebuild itself is a separate later go/no-go) | **PLANNED / NOT STARTED** as an environment: no bridge or agent stack is installed there yet. Bridge portability is **VERIFIED from source** — the bridge is a single host-agnostic file whose store, token, and binds all come from its environment — so standing this environment up later needs deployment, not development. **The Phase 4 design and build do not depend on this host existing** (§5) |
| A hosted (cloud) environment | An always-on hosted agent offering in the same product line; the owner's recorded rollout is local-first, with a hosted environment considered only if local proves usable | RTM R-18 discovery: no official cloud API verified; PLAN/recorded rollout order | **UNKNOWN / UNSUPPORTED for build.** No adapter can be designed against an unverified API (the project's standing rule). The registry design keeps an adapter-kind seam (§3.1) so a future cloud adapter can register without redesign — that seam is all Phase 4 builds for this candidate |
| Demo | The mock adapter's local sample dataset, present since Phase 1, labeled DEMO DATA whenever active (R-12) | source (`mock-adapter.ts`, mock demo actions) | **VERIFIED** — and decided: **Demo is not a registry entry** (§3.2) |
| A fixture environment | The contract-probe fixture bridge (throwaway store, stub data) the bridge test suite already runs against | source (`bridge/run_fixture_probe.py`, probe suite) | **VERIFIED as a test double** — Phase 4's second environment for build and acceptance testing, so switching is proven before any second live host exists (§5) |

## 3. Design

### 3.1 The environment registry (app, on-device)

A single versioned device-storage record replaces the single
connection record:

- Key `hermes.environments.v1`, value
  `{ version: 1, activeId: string | null, environments: EnvironmentEntry[] }`.
- `EnvironmentEntry = { id, name, kind: 'bridge', bridgeUrl, token,
  verifiedCapabilities?: { flags, verifiedAt } }`.
  `id` is a device-generated opaque identifier, stable for the
  entry's lifetime (caches and cursors key off it, §3.5 — not off
  the URL, which the user can edit). `kind` is the adapter-kind
  seam: `'bridge'` is the only kind built in Phase 4; a future
  cloud adapter (R-18, if an API is ever verified) adds a kind
  without changing the registry shape.
- The registry lives in the same device-local storage class as
  today's connection config. Tokens remain on-device, one per
  entry, entered through the same token field discipline as today
  (never in a URL — the existing `normalizeBaseUrl` rejections are
  reused unchanged for every entry).
- Registry operations: add (name + URL + token), edit (name, URL,
  token), remove (with its caches and cursor, §3.5), and set
  active. Removing the active entry leaves the app in Demo until
  the user picks another — never a silent fall-through to a
  different live board.

### 3.2 Demo is a separate axis, not an environment

Decision, with justification:

- Demo has none of an environment's semantics: no connection
  config, no token, no health, no store. Forcing it into the
  registry would give a non-connection the shape of a connection.
- Demo must exist when the registry is empty (first run, or after
  removing the last entry) — it is the app's zero-state, not one
  option among peers.
- The DEMO DATA labeling rules (R-12) key off the source being
  demo; keeping demo as the axis it already is preserves those
  rules verbatim.

So the source model becomes two-level: **source = Demo, or one
registered environment** (by id). The persisted source key
(`hermes.data-source.v1`) is extended to hold `'demo'` or an
environment id; Demo/Desktop as a binary disappears. Everything
that today branches on `source === 'demo'` branches on "no active
environment" instead — a mechanical change, verified surface by
surface in the app leg's tests (§5).

### 3.3 The adapter: one instance per environment, one active

**Chosen: per-environment adapter instances, created on demand,
exactly one active at a time.** The alternative — one singleton
adapter mutated on switch — is rejected:

- The adapter class is already effectively immutable-config: it is
  constructed from a config, keeps its connection state, board,
  agent profiles, health, and feed caches as instance state, and
  the app already rebuilds it whenever the config changes (§1.1
  #2, #7). Per-environment instances are the existing pattern,
  generalized — near-zero refactoring of adapter internals.
- A mutated singleton would need reset semantics the class does
  not have (its `disconnect()` clears the in-memory board but not
  health detail or stored caches), and any missed field becomes
  cross-environment state bleed — the exact failure Phase 4 exists
  to prevent.
- Instances for inactive environments are not kept polling: v1
  holds at most the active instance live; an inactive environment's
  displayed health is its last-known state, labeled with when it
  was taken (§3.5). A future all-environments overview can hold
  several instances without redesign — the instance model is what
  makes that possible later.

The workspace hook binds to the active environment's adapter
exactly as it binds today; switching swaps the adapter, and the
generation counter the hook already keeps discards in-flight
results from the previous environment.

### 3.4 Capability flags become per-environment state

- The Desktop adapter's flag constant remains what it is: the
  bridge-contract baseline — what the *contract* supports.
- What an environment is *enabled* for is separate, per-entry
  state (`verifiedCapabilities` in §3.1): the flag set that
  environment's own verification has earned, recorded when its
  Track C verification (§5) completes.
- A newly added or migrated-before-verification environment starts
  in the **read posture**: reads enabled; the Phase 2 write flags
  and the Phase 3 output flags off — regardless of what any other
  environment has enabled. Enablement is never inherited across
  environments, because the evidence for it (contract probes
  against that bridge, live acceptance) is per-bridge.
- `outputs.approve` stays `false` in every environment (no
  approval mechanism exists — deliverable 18 §3); `requests.complete`
  and `execution.cancel` likewise stay `false` (deliverable 15).

### 3.5 Per-environment state: caches, cursors, health

- **Board cache:** keyed by environment id
  (`hermes.desktop.board.v1:<envId>`), replacing the base-URL key.
  (The URL key worked while URL ≈ identity; once a URL can be
  edited or repointed, id is the only stable key. Migration maps
  the existing URL-keyed cache to the migrated entry, §4.)
  Clearing becomes per-environment: editing an entry clears only
  its own cache.
- **Unread cursor:** one cursor per environment
  (`hermes.desktop.notifications.v1:<envId>`), for the reason in
  §1.1 #4 — event ids are per-store. Demo keeps its own cursor
  under the demo axis. Switching environments therefore shows each
  board's unread count as that board left it; no cross-board
  suppression or flooding is possible.
- **Health / connection state:** LIVE / CACHED / OFFLINE (R-09)
  is computed per environment from that environment's adapter, as
  today. Inactive environments show last-known state with its
  timestamp and are never presented as freshly checked. The
  environment list in Settings shows each entry's last-known state
  the same way — per-environment health (R-17) without pretending
  to live-poll hosts that may be off.

### 3.6 Board identity — the Phase 4 safety core

With write controls live, the worst Phase 4 failure is a correct
action on the wrong board: Hold or Stop applied to a task on
environment A while the user believes they are looking at
environment B. Three layers, in order of strength:

1. **Persistent naming (app).** The active environment's *name* is
   rendered in the shell header next to the connection state, on
   every screen — not only in Settings. The name is the user's own
   label from the registry. Demo remains labeled DEMO DATA as
   today; a live environment is never shown without its name.
2. **Named confirmations (app).** Every Phase 2 write confirmation
   names the environment it will act on ("Hold this task on
   *<name>*?"), and the New Request form shows its target
   environment. This extends the existing confirm-first rule
   (deliverable 15) rather than adding a new interaction pattern.
3. **Bridge identity handshake (bridge + app).** The registry name
   is only what the user typed on the device; a URL — especially a
   tunnel hostname — can be repointed to a different host, and the
   app should not have to trust the label. The bridge therefore
   gains an operator-set identity, served by the endpoint the app
   already polls:
   - `GET /api/health` gains an additive `environment` object:
     `{ id, name, role }`, from bridge-host environment variables
     (`BRIDGE_ENV_ID`, `BRIDGE_ENV_NAME`, `BRIDGE_ENV_ROLE`), all
     optional. `role` is a free operator label (e.g. "primary",
     "always-on"). The payload stays public and counts-only-plus-
     identity: names and roles are operator-chosen labels, not
     secrets, and no configuration beyond them is exposed.
   - The app stores the identity it first verifies for an entry
     and compares on every health poll. A mismatch (the bridge
     reports a different id/name than the entry expects) surfaces
     as a distinct **identity-mismatch warning state** — visibly
     not LIVE — and write controls stay disabled until the user
     resolves it (update the entry or fix the host). Reads may
     continue from cache, labeled.
   - Until an entry has a verified identity (bridge not yet
     upgraded, or variables unset — health simply lacks the
     object), the app labels identity honestly as *"as configured
     on this device"* and the entry cannot pass its Track C
     verification (§5). Absence of identity is shown, never
     silently treated as a match.
   - The bridge's built-in board page shows the same name/role, so
     the host-side surface and the app can never present the same
     board under two different identities.

### 3.7 Registry management surface (Settings)

The Settings page's single connection form becomes:

- An **environment list**: name, last-known connection state with
  its timestamp (§3.5), identity state (verified / as-configured /
  mismatch), and actions — Use (set active), Edit, Remove.
- **Add / edit form**: the existing URL + token fields and their
  validation, plus the name field. Saving an edit to URL or token
  clears that entry's caches and resets its identity to
  unverified (the endpoint may now be a different bridge).
- The **Demo switch** stays where it is, as the separate axis
  (§3.2): Demo | <active environment name>.
- First run with an empty registry reproduces today's
  unconfigured behavior: Demo by default, and a prompt to add an
  environment — no dead end.

### 3.8 Security model — unchanged, per environment

- D-02 is preserved exactly, once per environment: one token per
  bridge, generated and held on that bridge's host, entered on the
  device, sent as the `X-Bridge-Token` header, never in a URL,
  bridges bound to private-network addresses only.
- No new credential types, no shared secrets between environments,
  no server-side registry: the registry exists only on the device,
  so losing or replacing a device loses the registry, not any
  host's security posture. A token for one environment grants
  nothing on another (each bridge checks only its own token —
  VERIFIED in the bridge's `_auth`).
- Removing an entry deletes its token, caches, and cursor from
  the device (§3.1, §3.5) — removal is the revocation story on
  the device side; host-side rotation is unchanged from D-02.

## 4. Migration — the existing connection becomes entry #1

On first run of the Phase 4 build, in the app, before any
registry UI is shown:

1. If `hermes.environments.v1` already exists, do nothing (the
   migration is idempotent and runs once).
2. Else, if the legacy connection record
   (`hermes.desktop.connection.v1`) exists and holds a non-empty
   URL: create the registry with one entry — id generated, name
   defaulting to **"Desktop"** (the vocabulary the Settings page
   already uses; the user can rename it), kind `'bridge'`, URL and
   token copied verbatim. Set it active, and map the persisted
   source: `'desktop'` becomes that entry's id; `'demo'` stays
   demo.
3. **Capability continuity:** the migrated entry is the one
   environment whose bridge legs *have* been verified (Phases 2–3
   Track C evidence exists for exactly this bridge), so it is
   recorded as verified with the current enabled flag set. This is
   not inheritance (§3.4) — it is the same bridge keeping its own
   evidence.
4. **Unread cursor continuity:** the existing global cursor
   (`hermes.desktop.notifications.v1`) was accumulated against
   this very board, so it is copied to the migrated entry's
   per-environment cursor key — unread state survives the upgrade
   exactly. Demo's cursor starts unset (null ⇒ unread starts at
   0, per the existing `countUnread` semantics).
5. **Board cache continuity:** the existing URL-keyed cache entry
   is re-keyed to the migrated entry's id, so the first post-
   upgrade launch can still render CACHED instead of a cold
   OFFLINE.
6. The legacy keys are left in place, unread, for one release as a
   downgrade safety net, and removed on the first registry save
   after migration. No data is deleted by the migration itself;
   removal of legacy keys happens only after the registry has
   been written successfully.
7. If the legacy record is absent or empty, the registry starts
   empty and the app behaves as today's unconfigured install
   (§3.7). Nothing is fabricated: no placeholder environment is
   created pointing anywhere.

## 5. Build plan

Parallel tracks in the established pattern; reads before writes,
bridge before flags (the Phase 2/3 enablement rule, applied per
environment).

**Track A — Bridge leg (local).**
1. Identity in `/api/health`: the additive `environment` object
   from `BRIDGE_ENV_ID` / `BRIDGE_ENV_NAME` / `BRIDGE_ENV_ROLE`
   (absent object when unset); the built-in board page shows the
   same name/role.
2. `BRIDGE_PORT` environment override for the listen port
   (default unchanged) — a test enabler: it lets a fixture bridge
   run on a second port on one host, which is how Track C tests
   two environments before a second live host exists.
3. Contract-probe additions: health carries identity when set and
   omits it when unset; identity values round-trip exactly; the
   fixture bridge on a second port answers independently of the
   primary port's bridge.
*Acceptance:* probe suite green including the new cases; the
deployed bridge's health payload read back with its identity
object present (the live environment's operator sets its name/role
as part of this leg's deployment — a configuration step on the
host, recorded like the Phase 3 roots deployment).

**Track A — DONE (Dec 9, 2026).** Both changes landed exactly as
designed: the additive `environment` object in `/api/health`
(absent when the variables are unset — verified both ways), the
board page showing the same name/role, and the `BRIDGE_PORT`
override with the default unchanged. Fixture evidence: the main
contract probe grew by the identity-absence check and the fixture
runner now stands up a second, identified bridge on its own port
and asserts independence (own store, own counts, own credential,
primary unaffected), with the read-only probe green against the
second bridge as well. Production: the live bridge's operator
identity is set (operator-chosen id / name / role labels, via the
host's environment and the launcher passthrough),
its health payload reads back with the identity object on both
binds, its board page carries the label, and a second-port
instance of the deployed file answered independently against a
throwaway store before being shut down and cleaned up.

**Track B — App leg (Replit Agent; GitHub stays source of truth).**
1. Registry storage + migration (§3.1, §4) with the legacy
   read-fallback; source model becomes Demo | environment-id.
2. Adapter factory: per-environment instances, one active (§3.3);
   per-environment capability posture (§3.4); per-environment
   cache and cursor keys (§3.5).
3. Settings registry UI (§3.7); shell identity display and named
   write confirmations (§3.6 layers 1–2); identity handshake
   consumption and the mismatch state (§3.6 layer 3).
4. Tests in the adapter-suite pattern: migration (populated,
   empty, and absent legacy records; cursor and cache continuity);
   switching isolation (two fixture environments — caches,
   cursors, capabilities, and boards never bleed across a switch);
   new-entry read posture; identity match / mismatch / absent
   states; demo axis unchanged (DEMO DATA labeling, demo actions).
*Acceptance:* full test suite + typecheck green in CI; demo mode
behavior unchanged apart from the source-model refactor; no
capability enablement changes for the migrated environment in
this track.

**Track B — DONE (Dec 9, 2026).** All three steps landed on
`main` via the Replit route, each verified from its actual CI
check runs (test-and-build + CodeQL green on every head):
(1) registry storage + migration + source model — the legacy
single connection converts to entry #1 (name "Desktop") with its
URL-keyed board cache re-keyed to the entry id, its notifications
cursor copied to the per-environment key, and its earned Phase
2/3 enablement recorded as that entry's verified capabilities;
legacy keys remain readable as a one-release downgrade net and
are removed on the first registry save after migration; an
absent/empty legacy record yields an empty registry with the
prior unconfigured behavior. (2) Adapter factory +
per-environment posture + identity handshake — one adapter
instance per environment, exactly one active; a new entry starts
in read posture and never inherits another environment's flags
(effective flags are the contract baseline intersected with the
entry's own verified set; the per-device push capability is not
gated per environment); the adapter reads the health payload's
identity object on every poll — first sight records it on the
entry as verified, a different id is a mismatch state that
forces write/output flags off while reads continue, and no
identity object is shown honestly as "as configured on this
device". (3) Settings registry UI + shell identity + named
confirmations — environment list with last-known state and
identity state, add / edit / remove (removing the active entry
returns the app to Demo, never to another live board), the
active environment's name persistent in the shell, a distinct
mismatch warning, and every Phase 2 write confirmation naming
its target environment. Final suite at the landing head: **123
tests passed / 0 failed across 8 files, typecheck + build
green**, including migration correctness, registry CRUD,
per-scope cursor independence, per-entry posture, and identity
match / mismatch / absent cases. A final registry-UI pass
brought the suite to **129 tests passed / 0 failed across 9
files**, adding a dedicated environment-isolation suite
(per-entry cache and cursor independence, per-entry posture,
switching, remove-active behavior). Track C (per-environment
verification + enablement, and the owner's in-app check) is the
remaining Phase 4 work; its code- and fixture-level replay
evidence is recorded in the backlog (S4-04), and the on-device
leg is the owner's in-app verification.

**Track C — Verification + enablement (per environment).**
1. Against the live environment: migration verified on a real
   device profile (the existing connection becomes entry #1 with
   its cursor, cache, and flags intact); switching live ↔ demo ↔
   live exercised; identity handshake verified against the Track A
   deployment (health identity matches the entry; a deliberate
   mismatch — pointing a test entry at the fixture bridge —
   produces the warning state and disabled writes).
2. Against the fixture environment: a second registry entry
   pointed at the fixture bridge (Track A step 2) completes the
   R-17 acceptance shape — **saved profiles for ≥2 environments;
   switching works** — with the fixture entry in read posture.
3. Enablement rule, stated once for the whole phase: an
   environment's write/output flags flip only after *that*
   environment's bridge contract probes and live acceptance pass
   (its own Track C). The migrated live environment's flags are
   already earned (§4 step 3); every future environment earns its
   own.
4. In-app verification by the project owner closes the phase's
   acceptance; until then the app leg is IMPLEMENTED BUT
   UNVERIFIED, per the standing rule for owner-only validations.
   A second *live* environment's verification waits for that host
   (D-05) and is explicitly not a Phase 4 build blocker.

**First three steps, in order:** (1) bridge identity fields +
`BRIDGE_PORT` + probe cases (Track A); (2) app registry storage +
migration + source-model refactor, flags untouched (Track B
step 1); (3) adapter factory + per-environment state keys
(Track B step 2).

### What Phase 4 does not need

- **No desktop wipe or rebuild.** The second local environment's
  preparation stays behind the D-05 backup-review gate; the
  registry is built and fully tested without it.
- **No new hosts.** One live environment plus the fixture bridge
  (and demo) satisfy the build and the R-17 acceptance shape.
- **No cloud account and no cloud API.** The hosted candidate is
  UNKNOWN (R-18); the registry's `kind` seam is the only
  cloud-facing artifact in this phase.
- **No new credential types and no bridge changes** beyond the
  additive health identity and the port override: no multi-store
  bridge, no server-side registry, no cross-environment anything.

## What this package does not do

- As a design package it implements nothing itself; the build
  outcomes are recorded in §5 (Track A and Track B DONE; Track C
  remains).
- It does not stand up the second local environment, schedule its
  host's rebuild, or pre-approve its capability flags — each of
  those is its own gated step (D-05; §5 Track C).
- It does not design a cloud adapter (R-18 stays UNKNOWN), an
  all-environments overview screen, or background polling of
  inactive environments — all three are named as future options
  the instance model permits, none is promised here.
- It does not change the bridge's credential model (D-02), add
  any bridge write, or merge the tenant concept with the
  environment concept (§1.1 #10).
