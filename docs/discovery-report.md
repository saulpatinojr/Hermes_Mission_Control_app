# Hermes Mission Control — Technical Discovery Report

**Version:** 0.2 (Desktop + Kanban sections evidenced; Cloud and Self-Hosted open)
**Date:** 2026-12-07 (v0.2 addendum: 2026-12-08)
**Reference environment:** Windows (ARM64) host, Hermes Agent v0.23.5
**Method:** Official Hermes documentation (hermes-agent.nousresearch.com) + read-only inspection and live operation of the reference installation, 2026-12-06/07. No credentials recorded. Classification per the discovery spec: VERIFIED / ASSUMED / UNKNOWN / UNSUPPORTED.

---

## 1. Platform identification (§3 of the discovery spec)

| Item | Finding | Status |
|---|---|---|
| Product | Hermes Agent, by Nous Research | VERIFIED |
| Installed version | v0.23.5 (MSIX package `NousResearchInc.HermesAgent`, package version 2026.7946.591.0, ARM64) | VERIFIED |
| Docs | https://hermes-agent.nousresearch.com/docs — incl. dedicated Kanban reference + tutorial, integrations, desktop pages | VERIFIED |
| Surfaces | Desktop app (Windows), CLI (`hermes`), gateway (messaging platforms), web dashboard (`hermes dashboard`) — all share one agent state | VERIFIED |
| Cloud offering | "Hermes Cloud" / Nous Portal exists (Free tier: free models only; always-on cloud agent is a paid Plus tier) — from Nous' public materials | VERIFIED (existence) |
| Cloud API | No public API documentation found during this pass | UNKNOWN |

## 2. Official Windows Desktop (§4)

- **Installation:** MSIX via the official installer; hermes home is `%LOCALAPPDATA%\hermes` (NOT `~/.hermes` — no such directory on the reference host). VERIFIED.
- **Runtime:** A gateway process runs under the desktop app (`gateway_state.json` reports the hermes home; argv is the package's `hermes_cli\main.py gateway run`). The kanban **dispatcher runs inside the gateway** by default (`kanban.dispatch_in_gateway`), ticking every 60s. VERIFIED (docs + live board behavior 2026-12-07).
- **Profiles:** Named, persistent agent profiles live at `%LOCALAPPDATA%\hermes\profiles\<name>` — each with its own config.yaml, .env, SOUL.md, skills. Created via `hermes profile create <name> --description "..."`; creation copies API keys from the default profile and syncs bundled skills. Four profiles created and operating (strategist, writer, editor, social). VERIFIED.
- **Networking (local):** Web dashboard on `127.0.0.1:9119` (started via `hermes dashboard`; live-verified HTTP 200, 2026-12-07). Pixel Office plugin serves `127.0.0.1:8113` (live-verified HTTP 200 on `/state` after plugin enable + a fresh session). Both bind localhost only. VERIFIED.
- **Dashboard authentication:** The kanban REST API is "protected by the dashboard's ephemeral session token" (official kanban reference). Token lifecycle, renewal, and whether an external client (bridge) may hold one are **not yet documented in what we've read**. **UNKNOWN — this is the key open question for the Desktop adapter.** Per architecture §5.1, the bridge must not rely on undocumented internal APIs without an explicit architectural decision. Options to evaluate in Phase 0: (a) bridge co-located with the dashboard, using its token flow as a first-party client would; (b) bridge drives the fully-supported CLI surface (`hermes kanban … --json`) instead of the REST API; (c) read-only SQLite access for reads + CLI for writes.
- **Storage:** Tasks/comments/links/runs/events persist in SQLite at `%LOCALAPPDATA%\hermes\kanban.db` (WAL). Sessions in `state.db`. VERIFIED (schema inspected read-only: tasks, task_links, task_comments, task_events, task_runs, task_attachments, kanban_notify_subs).
- **Tailscale:** The reference host is a tailnet member; the bridge pattern reaches it over the tailnet. Whether the dashboard binds beyond localhost for tailnet access was not changed or tested. ASSUMED (bridge pattern avoids needing it).

## 3. Hermes Kanban API (§7) — the core integration surface

All VERIFIED against the official reference and exercised live on 2026-12-07 unless noted:

- **Board/task model:** Statuses `triage → todo → ready → running → blocked → review → done → archived`; parent→child links gate promotion; comments are the inter-agent protocol; workspaces are `scratch` (ephemeral), `dir:<abs path>` (preserved), or `worktree`.
- **CLI (supported, scriptable):** `hermes kanban` verbs include create (--body-file, --assignee, --workspace, --tenant, --triage, --json), list, show, assign, reassign, comment, attach, complete, block, unblock, link/unlink, dispatch (nudge), decompose, specify, runs, stats, boards. Exercised: create + dispatch + list.
- **Auto-orchestration:** `kanban.auto_decompose: true` by default — a triage card is decomposed by an auxiliary LLM call into a task graph routed to profiles by their descriptions; the root completes after the graph. Live-verified 2026-12-07: one essay card fanned out to strategist → writer → editor → social cards; strategist and writer completed, editor ran with heartbeats, social gated behind it.
- **Dashboard REST API (documented):** `GET /api/plugins/kanban/board`, `GET/POST/PATCH /tasks`, comments, links, decompose/specify, `GET /profiles`, orchestration read/write, `POST /dispatch`. Auth = dashboard session token (see §2 open question).
- **Execution cancellation:** `reclaim` releases a worker claim; there is no documented "kill this run" verb semantics equivalent to a first-class cancel contract. **UNKNOWN** — treat per architecture §7.3: do not fake cancellation as a status change.
- **Duplicate decomposition observed:** one CLI `dispatch` nudge alongside the gateway tick produced two parallel graphs for one root (operator error on our side, but it proves the app must surface duplicate/parallel work honestly — and that idempotency keys exist on create for a reason). VERIFIED (observed).

## 4. HCW Content Forge (§9) — optional integration

- Agent-content API at `https://api-azure.hybridcloudworks.com/api/agent-content/v1`, Bearer agent key, per-capability switches (403 = capability off, 401 = bad key), 120 calls/min. VERIFIED (in production use since 2026-11-01).
- Drafts list/get/create/update, send-to-review, published reads. **Publishing and deletion do not exist for agent keys by design** (no switch, no endpoint). VERIFIED — satisfies the architecture's "Publishing: Disabled (Required)" decision natively.
- Request→output relationship: drafts carry `origin: "agent"`; a kanban card's completion metadata can record the draft id (the editor profile already posts drafts and reports the id). Formal linkage field = a Mission Control design choice, not an API feature. ASSUMED workable via completion metadata/comments.

## 5. Hermes Cloud (§5) and Self-Hosted (§6)

- Cloud API availability, auth, task operations, events: **UNKNOWN.** No public API docs found in this pass. Next step: a dedicated documentation/portal review before any Cloud adapter is designed. Do not assume parity with Desktop.
- Self-hosted: the reference install *is* effectively a self-hosted runtime (local gateway, local models via llama.cpp) wrapped by the Desktop app; the same CLI/kanban surfaces apply. A headless self-hosted deployment's specifics (service management, remote gateway) are **UNKNOWN** until a headless instance is stood up (a second host, when added, is the natural test bed).

## 6. Compatibility matrix (Desktop column evidenced; others honest)

| Operation | Desktop | Cloud | Self-Hosted |
|---|---|---|---|
| List requests | VERIFIED (CLI + REST + DB) | Unknown | ASSUMED (same runtime) |
| Create request | VERIFIED (CLI create exercised) | Unknown | ASSUMED |
| Read comments | VERIFIED | Unknown | ASSUMED |
| Post comment | VERIFIED (CLI verb exists; not yet exercised) | Unknown | ASSUMED |
| List agents | VERIFIED (profile list) | Unknown | ASSUMED |
| Agent status | VERIFIED (profile list gateway state; runs/heartbeats in DB) | Unknown | ASSUMED |
| Execution history | VERIFIED (task_runs, task_events) | Unknown | ASSUMED |
| Cancel execution | UNKNOWN (reclaim only) | Unknown | UNKNOWN |
| List outputs | VERIFIED via HCW API (drafts) | Unknown | ASSUMED |
| Subscribe to events | ASSUMED (kanban notify subscriptions exist in schema; dashboard tails task_events via WebSocket) | Unknown | ASSUMED |

## 7. Phase -1 exit criteria — status

- [x] Official platform identified
- [x] At least one supported integration method verified (Kanban CLI + dashboard, Desktop)
- [~] Authentication documented — Desktop local surfaces yes; dashboard-token-for-bridge OPEN (Phase 0 decision)
- [x] Core task and agent interfaces understood
- [x] Unsupported operations identified (agent-side publish/delete — by design; first-class cancel — not found)
- [~] Major security risks assessed — carried in the discovery spec §14; credential rules clear (keys stay on host; app holds no privileged secrets)
- [ ] Architecture updated with verified findings (next revision of the architecture doc)
- [ ] Phase 0 dependencies documented (below)
- [x] Phase 0 approved by the project owner — and Phase 1 accepted, D-03, 2026-12-08 (see §9)

## 8. Phase 0 dependencies (connectivity proof)

1. **Decision:** bridge↔Hermes surface for Desktop — REST-with-token vs CLI-first (recommendation: CLI-first for writes — fully supported, no token dependence; REST or DB reads for live views if the token question resolves cleanly).
2. Bridge runtime choice (Node/TypeScript per the architecture's language decision) on the reference machine, bound to the tailnet interface only, with a per-device token.
3. Project owner approval to proceed.

*Report v0.1 — prepared by Koda from live evidence, 2026-12-07. Cloud and self-hosted sections remain open by design and do not block the Desktop reference implementation, per the discovery spec §16.*

---

## 9. Addendum — Sprint 0/1 verified findings (v0.2, 2026-12-08)

Appended by the Sprint 0 assessment; the sections above are unchanged
except the Phase 0 approval checkbox. Classifications per the discovery
spec.

- **Bridge decision taken (was §8 item 1, OPEN):** the Phase 0 bridge was
  built as a single-file Python service — reads via read-only SQLite
  (`mode=ro`) on `kanban.db`, writes only via the supported
  `hermes kanban dispatch` CLI. It does **not** hold or use the dashboard
  session token, so the §2 open question is settled by avoidance and
  recorded as ADR 0001. **VERIFIED** (live since Phase 0; source in
  `bridge/`, contract probe green 9/9, S1-05a).
- **Bridge runtime (was §8 item 2):** Python 3 stdlib (not Node/TypeScript
  as the architecture assumed), port 8791, binds loopback + tailnet IP,
  published to the mobile client via Tailscale Serve HTTPS. **VERIFIED.**
- **End-to-end app verification:** the live board was viewed inside
  Mission Control in Desktop mode on a phone (V-01, 2026-12-08);
  Phase 1 subsequently **accepted (D-03)** with named exceptions
  (offline/cache leg R-09 and PWA install check V-03 remain UNVERIFIED;
  S1-02 deferred by the project owner). **VERIFIED.**
- **Compatibility matrix:** the Desktop column in §6 stands as written —
  every Desktop cell marked VERIFIED was re-checked in Sprint 0 and held.
  Cloud and Self-Hosted columns are unchanged (still honestly open).
- **Duplicate dispatch (was §3, observed):** root cause analysis is in
  progress with the Architect Team (S1-03). New evidence: two RCA worker
  runs failed from **context-window overflow on the 80B model in long
  sessions** — the served context is smaller than the agent framework
  assumes; this is now tracked as S1-11 (per-server context budget).
  **VERIFIED (failure mode), RCA PARTIAL.**
- **Smart-home plugin:** the official plugin's platform adapter now
  **connects** (new since v0.1), but its tools are still not granted to
  agents (`tools.override` reports "not granted"). Root cause open as
  S1-06. **PARTIAL.**
- **Service resilience:** of the five host services, only the two local
  inference servers restart automatically; the gateway, bridge, and web
  dashboard depend on manually started launchers (S1-02;
  controlled-reboot verification deferred by the project owner on
  2026-12-08). **VERIFIED.**
- **Automated testing:** at v0.1 there were zero automated tests anywhere
  in the system. The bridge contract probe (S1-05a) is the first; app
  adapter tests (S1-05b) and CI (S1-05c) are filed with the Replit track.
  **VERIFIED.**

*Addendum prepared by Koda from live evidence, 2026-12-08. Cloud and
self-hosted sections remain open by design.*
