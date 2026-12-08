# 03 — Architecture Assessment

**Project Hermes · Sprint 0 · Directive §18-C · December 8, 2026**

## Current architecture (as verified in Sprint 0)

```
 iPhone / Vision Pro                Surface Laptop Ultra (ltsurulta, tailnet 100.83.255.50)
 ┌──────────────────┐                ┌──────────────────────────────────────────────┐
 │ Mission Control  │  Tailscale     │  Bridge :8791 (Python stdlib, token auth)    │
 │ PWA (Replit)     │  Serve HTTPS   │   ├─ GET /api/health  (public, counts only)  │
 │  ├─ MockAdapter  ├───────────────▶│   ├─ GET /api/board   (auth; SQLite RO)      │
 │  └─ DesktopAdapter│                │   ├─ POST /api/dispatch (auth; CLI shell-out)│
 │     localStorage │                │   └─ GET /            (auth; spike page)     │
 │     config       │                │        │ reads              │ shells to      │
 └──────────────────┘                │        ▼                    ▼                │
        GitHub repo                  │   kanban.db (SQLite)   hermes kanban CLI     │
        = source of truth            │        ▲                    ▲                │
        (app code under app/)        │   Hermes gateway (dispatcher, 60s tick)      │
                                     │   ├─ 15 profiles (4 HCW + 11 Architect)      │
                                     │   ├─ llama :8080 (35B) · llama :8081 (80B)   │
                                     │   ├─ Dashboard :9119 · Pixel Office :8113    │
                                     │   └─ HA plugin (platform connected)          │
                                     └──────────────────────────────────────────────┘
        HCW (system of record): agent API (hermes key, 5 capabilities) · Second Brain / Obsidian
```

**Layers vs. the directive's target (§2).** Layer 1 (the AI OS) exists as behavior — natural-language objectives decompose and execute on the Kanban — but has no single documented interface; Saul experiences it through chat, the dashboard, and Mission Control. Layer 2 (execution ecosystem) is the most complete: local inference, two teams, Kanban, skills, integrations. Layer 3 (Mission Control) implements the read side of its contract; every control capability is hard-coded off, by design, until Phase 2.

## Integration boundaries

| Boundary | Mechanism | Verified state |
|---|---|---|
| App → Bridge | HTTPS via Tailscale Serve → 127.0.0.1:8791; `X-Bridge-Token` header; health probe unauthenticated | Contract verified at both ends (adapter source + live bridge probes) |
| Bridge → Kanban | SQLite read-only URI for reads; supported `hermes kanban dispatch` CLI for the one write | Working; the read path uses an internal store (see gap G-A1/R-03 — needs its ADR) |
| Gateway → Profiles | Hermes profiles with per-profile config/.env/skills; dispatcher assigns by routing descriptions | Working; 15 profiles served |
| Hermes → HCW | Agent API, per-agent keys, capability switches | Working; hermes key = exactly 5 capabilities; publish/delete do not exist for agents |
| Replit ↔ GitHub | Replit workspace commits/pushes to `main`; repo is source of truth | Working; workspace HEAD is one empty publish-marker commit ahead — real code identical at `33c7941` |
| Koda → Surface | SSH over Tailscale proxy; detached scheduled tasks for long work | Working; sessions drop ~30s (operational constraint, documented) |

## Communication paths — findings

- **The app↔bridge contract is coherent.** The adapter's expectations (public health, header auth, board envelope, status vocabulary) match the bridge's implementation point for point — unsurprising, since the Dec 7 fixes were driven by the adapter's actual behavior. The contract is, however, written down nowhere except the two codebases (gap G-A2).
- **Auth asymmetry is deliberate but undocumented.** `/api/health` is public because the app probes it before it has presented a token; the bridge accepts the token by query string because its own spike page needs a URL form. Both decisions are defensible; neither is recorded (no ADRs exist — `docs/adr/` is scaffolding).
- **The bridge is two products in one file:** a JSON API for the app and a self-refreshing HTML spike page. The page was the Phase 0 proof vehicle; it now shares fate with the production path (gap G-A4, decision D-02).

## Data ownership

| Data | Owner | Notes |
|---|---|---|
| Kanban tasks/comments/state | Hermes (kanban.db on the Surface) | Single writer (gateway); bridge reads RO |
| Content drafts | HCW (Content Forge) | Agents create/edit drafts; Saul publishes |
| Knowledge | HCW Second Brain (Obsidian vault) | Hermes writes only inside `Hermes\` folders |
| App connection config + board cache | The phone (localStorage) | Token never leaves the device except to the bridge |
| Source code + docs | GitHub repo | Except the bridge — see below |
| Agent credentials | Each host's `.env` / vault | Arch profiles hold none by design |

## Security boundaries

- **Network:** nothing public. The bridge binds loopback + tailnet IP only; remote access is Tailscale Serve (tailnet members only). No public inbound ports — consistent with ARC §5.3.
- **Auth:** a single shared bridge token gates everything except health counts. The app sends it header-only; the bridge also accepts query-string form. Token handling on the bridge is careful (failure logs record lengths, never values).
- **Blast radius:** the bridge's one write (dispatch) can start agent work but cannot publish, delete, or reach HCW. HCW keys are capability-scoped; the Architect Team holds no keys at all.
- **Weak points (detail in the gap analysis):** shared token + query auth (G-S1), token in browser localStorage (G-S2), unprotected `main` (G-S3), CodeQL not scanning TypeScript (G-S4).

## Architectural gaps (summary; ranked in deliverable 04)

1. **G-A1 — The bridge lives outside source control.** The only component Saul cannot rebuild from GitHub is the one everything mobile depends on. (Sprint 1, S1-01.)
2. **G-A2 — Contracts are described in `shared/contracts/` but implemented in `app/src/lib/hermes-types.ts`.** Two homes for one contract invites drift as Phase 2 adds write operations.
3. **G-A3 — Zero ADRs despite at least four real decisions** (bridge as sanctioned path, public health, token storage, PWA-first). The architecture doc's decision register still says "Proposed" for decisions already made in practice.
4. **G-A4 — Spike page coupled to the API service**, plus a dead duplicate `/api/health` branch in bridge.py (unreachable code after the auth gate — harmless, but it shows the file grew by patches).
5. **G-A5 — Undocumented repo surface:** `artifacts/api-server` (Express, `/api/healthz`) and `lib/db` (Drizzle) exist in the monorepo beyond the README's layout; their role in the product architecture is unstated.

## Target architecture (unchanged from the governing docs — Sprint 0 confirms it is the right shape)

The universal-architecture target stands: adapter contract in front of deployment-specific back ends, capability discovery driving the UI, honest states, one active environment first. Sprint 0 changes nothing in the target; it changes the *confidence*: the Desktop adapter column of the compatibility matrix can now be filled with verified entries for list-requests and health, "verify" remains correct for create/comment/reassign/cancel (Phase 2), and the Cloud column remains honestly UNKNOWN. The one addition Sprint 0 recommends: a **stack supervisor** as a named component of Layer 2 (proposal P-02) — today, service recovery is an emergent property of five unrelated scheduled tasks, and Dec 7 showed how that ends.
