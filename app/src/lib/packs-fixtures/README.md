# Synthetic pack fixtures

Every name, description, and body here is invented. The set is structurally
faithful to a recorded pack layout (manifest field set, `.apm/` layout,
frontmatter shapes, heterogeneous compatibility files including JSON stored
in `.yml` files, sibling agents) without copying any real pack content.

- `catalog/apm.yml` — root manifest; lists the four pack roots. Not a pack.
- `catalog/example-garden/` — normal single-agent pack, YAML compatibility,
  a skill with `references/`, contract + non-contract instructions.
- `catalog/example-harbor/` — three agents (primary supplied as data),
  JSON-in-`.yml` capability map and matrix, `optional-skills.yml`, a skill
  with `scripts/` and one with an `agents/` sidecar.
- `catalog/example-minimal/` — name+version manifest only, one skill, no
  agents/prompts/instructions/compatibility. Unknowns stay unknown.
- `catalog/example-oddkeys/` — unrecognised capability-map key set; prompt
  with no optional fields. Report the shape; do not crash or guess.
- `catalog/orchestrators/example-nested/` — nested non-pack decoy. A naive
  recursive `apm.yml` scan counting it (or the root) is wrong.
- `catalog-note.json` — the absent 22nd pack, recorded unknown.
- `supplied-data.json` — loss categories, primary/sibling and contract
  declarations, release tags, pack-root rule, YAML route, unknowns.

Root-manifest dependency entries and target names are synthetic
illustrations, not claims about any real manifest's exact values.
