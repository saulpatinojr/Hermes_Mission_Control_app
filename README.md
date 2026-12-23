# Hermes_Mission_Control_App

Hermes Mission Control: a universal mobile companion for Hermes agent
environments (Desktop, Cloud, and self-hosted) that eliminates invisible agent
work. Every request, agent, execution, and output is visible and manageable
from one interface. Development happens in Replit; this repository is the
source of truth.

## Status

Updated from `docs/delivery/status.md`, which holds the detail and the evidence.

| Part | State |
|---|---|
| Read-only board in the web app | Working; accepted by the owner on December 8, 2026 |
| Controls (create, comment, hold, assign, archive, stop) | Built and tested; not yet checked by the owner in the app |
| Outputs and notifications | Built and tested; not yet checked on a device |
| More than one Hermes environment | Built and tested; needs a second real environment |
| iPhone, iPad and Vision Pro apps | Released to TestFlight; checked on iPhone only |
| Pixel Office view | Built; not yet checked on a device |

A demo mode with clearly labelled sample data works without any connection.

## Getting started

- The app is built in Replit (workspace: Hermes Mission Control) and published
  from there; this repo holds the source, the bridge, and the contracts.
- Read `docs/hermes-universal-architecture.md` before changing anything: it is
  the governing design, including the adapter contracts and the phase roadmap.
- `docs/discovery-report.md` records what Phase -1 discovery verified against
  the live Hermes deployment.
- Layout: `app/` (the PWA), `ios/` (the native iPhone, iPad and Vision Pro
  apps), `bridge/` (the independently deployable bridge service),
  `shared/contracts/` (the adapter contracts every deployment implements),
  `docs/` (architecture, discovery, decision records).
- Current delivery status: `docs/delivery/status.md`.

## Checks and releases

- Changes reach `main` through a pull request. CI
  (`.github/workflows/ci.yml`) lints, tests, typechecks and builds the app
  and runs the bridge probes; CodeQL scans the workflows, the Python bridge
  and the TypeScript; `.github/workflows/ios.yml` builds and tests the native
  apps for changes under `ios/`.
- To run the same checks locally: `pnpm install --frozen-lockfile`, then
  `pnpm lint`, `pnpm test`, `pnpm typecheck`; for the bridge,
  `python3 bridge/run_fixture_probe.py`. Node and pnpm versions are pinned in
  `.node-version` and the `packageManager` field of `package.json`.
- A TestFlight release is a version tag (`ios-v<version>`) on a commit that
  is on `main`; see `ios/README.md`.
- The web app is published from Replit, together with a small API server
  (`artifacts/api-server`, a health route only) that the Replit deployment
  builds and runs; see `.replit` and `artifacts/*/.replit-artifact/`. The
  bridge is copied to its host by hand. Neither is deployed by a workflow in
  this repository, so a change to `artifacts/api-server` or its dependencies
  reaches production when the Replit workspace next syncs and republishes.
- Licence: MIT (`LICENSE`). Security reports: `.github/SECURITY.md`.

## Repository standards

This repository was created from the organisation's template repository. It carries:

- `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `CHANGELOG.md`,
  `.github/SECURITY.md`, `.github/CODEOWNERS`, `.github/PULL_REQUEST_TEMPLATE.md`
- `.github/ISSUE_TEMPLATE/` (bug, feature, ADR, FinOps finding,
  infrastructure change), `.github/labels.json`, `.github/release.yml`, and
  `.github/templates/` (blog, gist, task and workflow-document writing
  templates; not loaded by GitHub)
- `.github/workflows/codeql.yml` with `.github/codeql/codeql-config.yml`,
  `.github/workflows/dependency-review.yml`, `.github/dependabot.yml`
- `.github/copilot-instructions.md`,
  `.qlty/qlty.toml` (Qlty), `.yamllint.yaml`, `.markdownlint.yaml`
- `.editorconfig`, `.gitattributes`, `.gitignore`, `docs/adr/`

Setup that no file can carry (the Qlty and GitGuardian apps, the CodeQL and
ruleset settings) is listed in `docs/TEMPLATE.md`. Delete that file once each
item there has been checked in the browser.
