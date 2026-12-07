# Hermes_Mission_Control_App

Hermes Mission Control: a universal mobile companion for Hermes agent
environments (Desktop, Cloud, and self-hosted) that eliminates invisible agent
work. Every request, agent, execution, and output is visible and manageable
from one interface. Development happens in Replit; this repository is the
source of truth.

## Getting started

- The app is built in Replit (workspace: Hermes Mission Control) and published
  from there; this repo holds the source, the bridge, and the contracts.
- Read `docs/hermes-universal-architecture.md` before changing anything: it is
  the governing design, including the adapter contracts and the phase roadmap.
- `docs/discovery-report.md` records what Phase -1 discovery verified against
  the live Hermes deployment.
- Layout: `app/` (the PWA), `bridge/` (the independently deployable bridge
  service), `shared/contracts/` (the adapter contracts every deployment
  implements), `docs/` (architecture, discovery, decision records).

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

Setup that no file can carry is listed in `docs/TEMPLATE.md`; delete that file
once the checklist there is done.
