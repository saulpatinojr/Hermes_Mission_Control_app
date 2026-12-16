# Changelog

All notable changes to this repository are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html) where it versions
anything.

Add an entry under **Unreleased** in the same pull request as the change.
Several open pull requests collide on this section, so when two are open at
once, merge one before rebasing the next.

## [Unreleased]

### Added

- Bridge: `/api/health` reports `protocol_version` (1) so clients can detect a bridge older or newer than the contract they were built for. Clients do not enforce it yet.

- Repository created from the template.
- Mission Control seed: universal architecture (v0.3), technical discovery checklist, and Phase -1 discovery report in `docs/`; monorepo structure (`app/`, `bridge/`, `shared/contracts/`).
- Template instantiated for the node-typescript stack: project README, CODEOWNERS, Dependabot pruned to existing manifests, CodeQL covers JavaScript/TypeScript, Qlty stack plugins appended.

### Changed

### Fixed

### Security

- Bridge: the shared token is accepted in the `X-Bridge-Token` header only; a token in a URL no longer authenticates on any route. The Phase 0 HTML page at `GET /` is removed. If the shared token was ever opened in a URL, rotate it.
- Bridge: `hermes kanban dispatch` is started directly, like the other verbs, with the executable resolved to an absolute path (`BRIDGE_HERMES_BIN` or `PATH`); nothing goes through a shell.
- Bridge: logs no longer record token lengths. An optional origin allowlist (`BRIDGE_ALLOWED_ORIGINS`) can replace the wildcard CORS origin.
