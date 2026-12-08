# Hermes Mission Control

A phone-first PWA for seeing and controlling Hermes agent work in
one place — board status, agents, approvals, and outputs — talking to
Hermes on the host machine through a small bridge over Tailscale. GitHub is
the source of truth; the Replit workspace is linked to this repo and must
not drift from it.

## Run & Operate

- `pnpm --filter @workspace/hermes-mission-control run dev` — run the Mission Control app (Vite dev server)
- `pnpm --filter @workspace/api-server run dev` — run the API server (port 5000)
- `pnpm run typecheck` — full typecheck across all packages
- `pnpm run build` — typecheck + build all packages
- `pnpm --filter @workspace/api-spec run codegen` — regenerate API hooks and Zod schemas from the OpenAPI spec
- `pnpm --filter @workspace/db run push` — push DB schema changes (dev only)
- Required env: `DATABASE_URL` — Postgres connection string (API server / db packages only; the Mission Control app itself talks to the bridge, not the DB)

## Stack

- pnpm workspaces, Node.js 24, TypeScript 5.9
- App: React + Vite, Tailwind CSS, Radix UI, wouter routing, TanStack Query
- API: Express 5
- DB: PostgreSQL + Drizzle ORM
- Validation: Zod (`zod/v4`), `drizzle-zod`
- API codegen: Orval (from OpenAPI spec)
- Build: esbuild (CJS bundle) for the API server; Vite for the app

## Where things live

- `app/` — the Mission Control PWA (package `@workspace/hermes-mission-control`). Phase 1 is read-only, built against the adapter contracts in `shared/contracts/`, with a clearly labeled MockAdapter (Demo mode) and a DesktopAdapter that talks to the bridge.
- `bridge/` — the Mission Control bridge: a single-file Python service that runs on the Hermes host machine, reads the Hermes kanban board read-only, and exposes it to the app over Tailscale. See `bridge/README.md` for the contract.
- `shared/contracts/` — the adapter contracts both app modes implement; the source of truth for app↔data behavior.
- `artifacts/api-server/` — the Express API server artifact. `artifacts/hermes-mission-control/` and `artifacts/mockup-sandbox/` are Replit artifact shells; the living app code is in `app/`.
- `lib/db/` — Drizzle schema + DB client for the API server's Postgres. The Mission Control app does not use it; board data lives in Hermes' own `kanban.db` on the host and reaches the app only through the bridge.
- `lib/api-spec/`, `lib/api-zod/`, `lib/api-client-react/` — OpenAPI spec and its generated clients/schemas (regenerate, don't hand-edit).
- `docs/` — governing documents: `hermes-universal-architecture.md` and `hermes-technical-discovery.md` govern the build; `docs/discovery-report.md` records verified findings; decisions live in `docs/adr/`; delivery evidence in `docs/delivery/`.
- `overlays/` — repo-template overlays (node-typescript, python, terraform-ansible) inherited from the template repo. **Keep, unused by the app** — retained as scaffolding reference (S1-08 decision, 2026-12-08).
- `scripts/` — repo initialization scripts plus `post-merge.sh`, which `.replit` wires as the post-merge hook. **Keep, in use.**
- `docs/TEMPLATE.md` — the document template for `docs/`. **Keep.**

## Architecture decisions

- PWA first; native iOS is a Phase 5 evaluation, not a current target (ADR 0004).
- The bridge is the sanctioned Desktop integration path: read-only SQLite reads, writes only through the supported Hermes CLI (ADR 0001).
- `GET /api/health` on the bridge is public by design and returns counts only (ADR 0002).
- The bridge token is entered by the user and stored on-device; it is never baked into the app or held by a cloud service (ADR 0003).
- Full decision register: `docs/delivery/08-decision-register.md`.

## Product

- **Demo mode:** MockAdapter with clearly labeled sample data — the board, agents, and request views are fully demonstrable with no live connection.
- **Desktop mode:** DesktopAdapter reads the real Hermes kanban board from the host machine via the bridge (Tailscale Serve HTTPS + token). Phase 1 is read-only and was accepted by the project owner on 2026-12-08 (D-03).
- Roadmap phases (gated, in `docs/delivery/`): Phase 2 operational controls, Phase 3 outputs & notifications, Phase 4 multiple environments, Phase 5 native evaluation, Phase 6 Pixel Office screen.

## User preferences

- GitHub is the permanent home and source of truth; reconcile the Replit workspace to it, never the other way around.
- Work stays in draft: no publishing, no external communications, no purchases from this repo's workflows.
- Owner-only validations (e.g. in-app phone tests) are marked IMPLEMENTED BUT UNVERIFIED until the owner performs them; do not block other work on them.

## Gotchas

- Never commit `.github/workflows/` changes through the GitHub connector snapshot route — CI workflow files land via the Replit workspace git route instead (S1-05c).
- The bridge's production launcher on the host embeds its token; the repo copy of `bridge/run-bridge.ps1` reads `BRIDGE_TOKEN` from the user environment instead. Never commit a token.
- `pnpm` only — the root `preinstall` script rejects npm/yarn lockfiles.

## Pointers

- See the `pnpm-workspace` skill for workspace structure, TypeScript setup, and package details
- Bridge contract: `bridge/README.md`; security hardening design: `docs/bridge-security-hardening-design.md`
