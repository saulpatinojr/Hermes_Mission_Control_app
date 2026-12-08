# 03 — Architecture Assessment

**Project Hermes · December 2026**

## Current architecture (as verified)

```
 Client devices                     Local agent host
 (phone / tablet / headset)         ┌──────────────────────────────────────────────┐
 ┌──────────────────┐               │  Bridge :8791 (Python stdlib, token auth)    │
 │ Mission Control  │  Private-     │   ├─ GET /api/health  (public, counts only)  │
 │ PWA              │  network      │   ├─ GET /api/board   (auth; SQLite RO)      │
 │  ├─ MockAdapter  │  HTTPS tunnel ├─ POST /api/dispatch (auth; CLI shell-out)│
 │  └─ DesktopAdapter│──────────────▶│   └─ GET /            (auth; status page)    │
 │     on-device    │               │        │ reads              │ shells to      │
 │     config       │               │        ▼                    ▼                │
 └──────────────────┘               │   kanban.db (SQLite)   hermes kanban CLI     │
        GitHub repo                 │        ▲                    ▲                │
        = source of truth           │   Hermes gateway (dispatcher, 60s tick)      │
        (app code under app/)       │   ├─ 15 profiles (4 content + 11 Architect)  │
                                    │   ├─ Local model A (large context)           │
                                    │   ├─ Local model B (larger, bounded tasks)   │
                                    │   ├─ Dashboard · Visual office UI            │
                                    │   └─ Integration plugins (platform adapters) │
                                    └──────────────────────────────────────────────┘
        Content platform (system of record for drafts): scoped agent API · knowledge vault
```

**Layers vs. the target architecture.** Layer 1 (the AI OS) exists as behavior — natural-language objectives decompose and execute on the kanban — but has no single documented interface; it is experienced through chat, the dashboard, and Mission Control. Layer 2 (execution ecosystem) is the most complete: local inference, two agent teams, kanban, skills, integrations. Layer 3 (Mission Control) implements the read side of its contract; every control capability is hard-coded off, by design, until Phase 2.

## Integration boundaries

| Boundary | Mechanism | Verified state |
|---|---|---|
| App → Bridge | HTTPS via a private-network tunnel to the host's loopback; `X-Bridge-Token` header; health probe unauthenticated | Contract verified at both ends (adapter source + live bridge probes) and end-to-end in-app |
| Bridge → Kanban | SQLite read-only URI for reads; supported `hermes kanban dispatch` CLI for the one write | Working; the read path uses the internal store under ADR 0001 (the sanctioned-path decision) |
| Gateway → Profiles | Hermes profiles with per-profile config/environment/skills; dispatcher assigns by routing descriptions | Working; 15 profiles served |
| Hermes → Content platform | Agent API, per-agent keys, capability switches | Working; the Hermes key carries exactly the approved capabilities; publish/delete do not exist for agents |
| App workspace ↔ GitHub | The app workspace commits/pushes to `main`; the repo is source of truth | Working; workspace may carry publish-marker commits ahead of origin — real code is reconciled against `main` |
| Orchestration → Host | Management channel over the private network; long work runs detached | Working; short session lifetimes are an operational constraint, handled by detached tasks |

## Communication paths — findings

- **The app↔bridge contract is coherent.** The adapter's expectations (public health, header auth, board envelope, status vocabulary) match the bridge's implementation point for point. The contract is, however, written down nowhere except the two codebases and the bridge README (gap G-A2).
- **Auth asymmetry is deliberate and now documented.** `/api/health` is public because the app probes it before it has presented a token; the bridge also accepts the token by query string because its built-in status page needs a URL form. Both decisions are recorded in ADRs 0002 and 0003.
- **The bridge is two products in one file:** a JSON API for the app and a self-refreshing HTML status page. The page was the Phase 0 proof vehicle; it now shares fate with the production path (gap G-A4, decision D-02).

## Data ownership

| Data | Owner | Notes |
|---|---|---|
| Kanban tasks/comments/state | Hermes (kanban database on the host) | Single writer (gateway); bridge reads read-only |
| Content drafts | Content platform | Agents create/edit drafts; the project owner publishes |
| Knowledge | Knowledge vault | Agents write only inside designated agent folders |
| App connection config + board cache | The client device (on-device storage) | Token never leaves the device except to the bridge |
| Source code + docs | GitHub repo | The bridge is included (backlog S1-01, done) |
| Agent credentials | Each host's environment files / vault | Architect profiles hold none by design |

## Security boundaries

- **Network:** nothing public. The bridge binds loopback + the private-network interface only; remote access is exclusively through the private-network HTTPS tunnel (members only). No public inbound ports — consistent with the architecture's non-goals.
- **Auth:** a single shared bridge token gates everything except health counts. The app sends it header-only; the bridge also accepts query-string form. Token handling on the bridge is careful (failure logs record lengths, never values).
- **Blast radius:** the bridge's one write (dispatch) can start agent work but cannot publish, delete, or reach the content platform. Content keys are capability-scoped; the Architect Team holds no keys at all.
- **Weak points (detail in the gap analysis):** shared token + query auth (G-S1), token in browser storage (G-S2), unprotected `main` (G-S3), code scanning not yet covering the TypeScript app (G-S4).

## Architectural gaps (summary; ranked in deliverable 04)

1. **G-A1 — The bridge lived outside source control.** *(Resolved: backlog S1-01 — the implementation is in the repo, hash-verified against the running copy.)*
2. **G-A2 — Contracts are described in `shared/contracts/` but implemented in `app/src/lib/hermes-types.ts`.** Two homes for one contract invites drift as Phase 2 adds write operations.
3. **G-A3 — ADRs were missing despite at least four real decisions** (bridge as sanctioned path, public health, token storage, PWA-first). *(Resolved: ADRs 0001–0004 filed.)*
4. **G-A4 — Status page coupled to the API service**, plus a dead duplicate `/api/health` branch in the bridge code (unreachable after the auth gate — harmless, but it shows the file grew by patches).
5. **G-A5 — Undocumented repo surface:** `artifacts/api-server` (Express) and `lib/db` (Drizzle) exist in the monorepo beyond the README's layout; their role is now documented in `replit.md` (template residue, not product).

## Target architecture (unchanged — the assessment confirms the shape)

The universal-architecture target stands: an adapter contract in front of deployment-specific back ends, capability discovery driving the UI, honest states, one active environment first. The assessment changes the *confidence*, not the target: the Desktop adapter column of the compatibility matrix can now be filled with verified entries for list-requests and health; "verify" remains correct for create/comment/reassign/cancel (Phase 2); the Cloud column remains honestly UNKNOWN. One addition is recommended: a **stack supervisor** as a named component of Layer 2 (proposal P-02) — today, service startup is an emergent property of several unrelated scheduled tasks.
