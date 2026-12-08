# 13 — Manifest Reconciliation (S1-09)

**Project Hermes · Sprint 1 · December 2026**
**Classification: VERIFIED — manifest v2 implemented; deploy re-run and independent recount matched.**

## Finding

The Architect Team manifest (built from Agent Packs source commit `367c3f1`)
originally recorded only pack skills per profile. A fresh on-disk count of
every profile's `skills/` directory shows a **uniform +12** on every one of
the 11 profiles — the shared skill set copied into each profile:

| Profile | Manifest (pack) | On disk (total) | Diff |
|---|---|---|---|
| agentic-orchestrator | 6 | 18 | +12 |
| azure-cloud-architect | 18 | 30 | +12 |
| aws-cloud-architect | 17 | 29 | +12 |
| google-cloud-architect | 20 | 32 | +12 |
| terraform-expert-engineer | 9 | 21 | +12 |
| docker-senior-engineer | 6 | 18 | +12 |
| github-expert-engineer | 18 | 30 | +12 |
| python-distinguished-engineer | 18 | 30 | +12 |
| typescript-distinguished-engineer | 20 | 32 | +12 |
| infrastructure-pr-reviewer | 8 | 20 | +12 |
| finops-professional-practitioner | 8 | 20 | +12 |
| **Total** | **148** | **280** | **+132 (11 × 12)** |

## Manifest v2 (the fix, implemented)

Per profile, the single `skill_count` is replaced by two fields:

- `pack_skill_count` — skills from the profile's own pack.
- `total_skill_count` — everything on disk in that profile's `skills/`
  (pack + shared), i.e. what a verify-mode re-run must reproduce exactly.

Plus a top-level `shared_skill_count: 12` so the arithmetic is auditable:
`total = pack + shared` for every profile.

Implementation, in the Agent Packs deploy tooling:

- The build script now emits `pack_skill_count` per profile (the single
  `skill_count` is gone), `total_skill_count: null` in the staged manifest,
  `manifest_version: 2`, and a top-level `shared_skill_count: null`
  placeholder.
- The deploy script now fills `total_skill_count` from the on-disk count
  after each profile's re-sync, computes `shared_skill_count = total − pack`
  per profile, asserts it is uniform, and writes the enriched manifest.

**Method correction found during implementation:** the +12 shared entries
are shared *category directories* (apple, autonomous-ai-agents, creative,
devops, email, media, note-taking, productivity, research, social-media,
software-development, web) whose skills are nested — they carry no top-level
`SKILL.md`, so the deploy script's original count (top-level `SKILL.md`
directories only) read them as 0. The v2 total counts every non-hidden
subdirectory of `skills/`, matching the verified counts above.

## Verification

Deploy re-run completed; the manifest read back as version 2 with
`shared_skill_count: 12`; an independent recount of every profile's `skills/`
directory matched `total_skill_count` for all 11 profiles (sum 280; pack
sum 148).
