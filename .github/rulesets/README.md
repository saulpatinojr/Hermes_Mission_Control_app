# Repository rulesets

These two files are the protection rules for this repository, kept here so
they are reviewed like code. GitHub does not read them from the repository:
they take effect only after they are imported once in the repository
settings.

## Import

1. Open **Settings → Rules → Rulesets**.
2. Choose **New ruleset → Import a ruleset** and pick a file from this folder.
3. Check that **Enforcement status** is **Active**, then **Create**.

Do this for both files.

## What they do

| File | Effect |
| --- | --- |
| `protect-main.json` | Changes reach `main` only through a pull request whose `test-and-build`, `bridge-fixture` and three CodeQL checks passed. `main` cannot be deleted or force-pushed. No approving review is required, so the owner can still merge alone. |
| `ios-release-tags.json` | An `ios-v*` tag cannot be moved or deleted once pushed, so a TestFlight build always maps to one commit. |

Nobody is on the bypass list. In an emergency the owner can set a ruleset to
**Disabled** in the same settings page and re-enable it afterwards.

The iOS checks are not required, because they run only for changes under
`ios/`; a required check that never starts would block every other pull
request.

If a job in `ci.yml` or `codeql.yml` is renamed, update the check name in
`protect-main.json` and in the imported ruleset together.
