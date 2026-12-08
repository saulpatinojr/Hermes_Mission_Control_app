# 13 — S1-09 Manifest Reconciliation

**Project Hermes · Sprint 1 · December 8, 2026 · Koda**
**Classification: VERIFIED counts; manifest v2 field spec ready to apply.**

## Finding (read live from the Surface, Dec 8 ~03:12 CT)

`arch-team-manifest.json` (built 2026-12-08T06:42:56Z, source commit 367c3f1)
records only pack skills per profile. A fresh on-disk count of every profile's
`skills/` directory shows a **uniform +12** on every one of the 11 profiles —
the shared skill set copied into each profile — exactly the Sprint 0 finding,
now re-verified profile by profile:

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

## Manifest v2 spec (the fix)

Per profile, replace the single `skill_count` with two fields:

- `pack_skill_count` — skills from the profile's own pack (today's `skill_count`).
- `total_skill_count` — everything on disk in that profile's `skills/`
  (pack + shared), i.e. what a verify-mode re-run must reproduce exactly.

Plus a top-level `shared_skill_count: 12` so the arithmetic is auditable:
`total = pack + shared` for every profile. Acceptance check: a verify-mode
re-run counts directories on disk and asserts equality with `total_skill_count`
per profile — with the counts above, it passes today.

## Status

Counts VERIFIED. Applying the v2 fields means editing the manifest generator
in the Agent Packs deploy tooling; that edit is the remaining step and is
unblocked (no gate applies — it is Koda-owned tooling bookkeeping).

## Completion — Dec 8, 2026 ~03:40 CT: ✅ DONE

Manifest v2 is implemented and verified end to end:

- `scripts/build-arch-team.py` (agent-packs-review) now emits
  `pack_skill_count` per profile (the single `skill_count` is gone),
  `total_skill_count: null` in the staged manifest, `manifest_version: 2`,
  and a top-level `shared_skill_count: null` placeholder.
- `scripts/deploy-arch-team.ps1` now fills `total_skill_count` from the
  on-disk count after each profile's re-sync, computes
  `shared_skill_count = total − pack` per profile, asserts it is uniform,
  and writes the enriched manifest to
  `Hermes-Team\arch-team-manifest.json`.
- **Method correction found during implementation:** the +12 shared entries
  are shared *category directories* (apple, autonomous-ai-agents, creative,
  devops, email, media, note-taking, productivity, research, social-media,
  software-development, web) whose skills are nested — they carry no
  top-level `SKILL.md`, so the deploy script's original count (top-level
  `SKILL.md` dirs only) read them as 0. The v2 total counts every
  non-dot subdirectory of `skills/`, matching the verified counts above.
- **Verification (fresh, on the Surface):** deploy re-run completed;
  manifest read back as version 2, `shared_skill_count: 12`; an independent
  recount of every profile's `skills/` directory matched
  `total_skill_count` for all 11 profiles (sum 280; pack sum 148).
