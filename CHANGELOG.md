# Changelog

All notable changes to this repository are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html) where it versions
anything.

Add an entry under **Unreleased** in the same pull request as the change.
Several open pull requests collide on this section, so when two are open at
once, merge one before rebasing the next.

## [Unreleased]

### Changed

- A home screen widget in two sizes shows how many tasks are being worked on, stuck, waiting for you and ready, and always the time the numbers are from. It never shows a task name.

- The lists behind the Office’s numbers and “needs you” look like the work board, and waiting tasks can be answered right there. The two older forms for approving and changing the agent are gone.

- The Watcher, the agent the board calls “default”, has a place of its own: a lighthouse robot, a job line, an agent page and its name in notifications. Handing it a task sends the board the name it knows.

- “While you were away” on the History page plays the real changes since you last looked, one after the other, in the Office. It replaces the slider that looked back at recent activity.

- Agents move between the break room and their desks, and make a small jump, when their work really changes. With Reduce Motion on, nothing moves.

- A connection page says what the app can see right now, since when it has been running, and which interruptions it saw before. Tap the tag at the top of any page to open it. While the board can’t be reached, the work board and the Office say why, from when the shown board is, and dim the room.

- When nothing runs and nothing waits for you, the Office shows a quiet moment: what got finished today on a shelf, what can start next, and everyone resting.

- Settings has four short groups. Connection checks, addresses and tokens moved under Technical details.

- Documents are grouped by day, with the agent that wrote each one, the task it is for and a choice of agents at the top. A document opens on a clean page with headings, lists and paragraphs in place of raw text, four text sizes and a share button, and work that waits for your review can be approved or sent back right under it. Pictures and other files say that they open on your computer only.

- One search finds tasks, documents and agents, also by what an agent is good at. It opens from the work board, the Office and History.

- Updates is now History. It shows one day at a time, today and the four days before: how many tasks finished, failed, got stuck or came to you, then each one with its agent, its time and how long it took or why it stopped. Today also says what is still to come. Older changes stay loaded when the board refreshes.

- An agent has one page everywhere, in place of two sheets and the agent list: its robot, what it is for, what it is good at, its record, what it is doing and what it finished.

- Handing over a task is a page of its own. You pick the agent by its robot, write the task and what the agent should know, and see it arrive: on the board, with its instructions, and picked up.

- The work board is new. It starts with the tasks that need you, each with the agent’s own question and the answer right there: Approve or Send back for work that waits for your review, Answer or Give to another for work that is stuck. Under them stand what is being worked on and for how long, what comes next, and what was finished today and how long it took. Four choices (All, Waiting on you, Stuck, Today) replace the three filter menus. Before an answer is sent, the app reads the task once more and stops if it changed.

- A task has one page everywhere. It shows who has the task, what they ask, where the time went, what came out of it, its documents and notes, and what happened in plain words. Hold, stop, put away and give to another moved into the menu at the top.

- Agents are easier to tell apart. Every robot on the roster holds the tool of its job (a blueprint, a key, a calculator, a pencil), and each team wears a uniform of its own: a work vest for the builders, a striped scarf for the storytellers. A two-word job, such as "Azure architect" or "Cost analyst", stands under every name in the Office, the Overview and the agent pages.

- The Office and Overview have a new look on iPhone, iPad and Vision Pro: a pixel control room, sunny in light mode and at night in dark mode. A wall screen shows what is working, stuck, waiting for review and ready, and each number opens its list. Agents with work sit at a desk that says who they are, how the work is going and what it is; the others wait in the break room. A strip at the top says which tasks need you. Overview uses the same panels, wall screen and faces.

- Every agent on the roster has a robot of its own, drawn for its job, in the app and on notifications. Its eyes show the state: open for working, crossed for stuck, looking aside for waiting, closed for resting. `ios/scripts/generate-agent-pictures.py` draws all of them, writes `RobotArtData.swift` and the notification pictures, and replaces the pictures of ten retired agent names. Notifications now know the 18 current names, and a test keeps that list equal to the roster.

- The README has a status table, and `replit.md` says correctly what `docs/TEMPLATE.md` is: a setup checklist, not a document template.

### Added

- The bridge can answer a task that waits in review: `approve` saves your note and finishes the task, and `send-back` saves your reason and returns the task to the agent that did it. Both check first that the task is still in review and change nothing when it isn’t. `/api/health` now lists what the bridge can do to a task, so the app offers only answers that the computer understands. Tested against the fixture board, not yet against a live one.

- The bridge can send notifications to iPhone, iPad and Vision Pro. Once an Apple notification key is set on the host, `bridge/native_push_apns.py` tells each registered phone when an agent finishes, gets stuck, needs approval or fails. It sends each event once, sends nothing older than an hour after the bridge has been off, and stops when a device's access is removed. A device that was approved with a code can now turn notifications on too, and the app says when the computer isn’t set up to send yet. `deploy-bridge.ps1` copies the two notification files with the rest. Not yet tried with a real phone; `bridge/README.md` lists the settings.

- `bridge/deploy-bridge.ps1`: one command on the host that checks the four bridge files and the `hermes` executable, backs up, copies, verifies, runs the doctor, and optionally restarts the bridge and replaces the shared token. `run-bridge.ps1` now runs the `bridge.py` beside it instead of a fixed path.

- `.github/rulesets/`: the protection rules for `main` and for `ios-v*` release tags as importable files, with import steps. They take effect only once imported in the repository settings.

- Bridge settings file (B1): the bridge and its doctor resolve the database path, port, identity labels and extra output folders from an optional JSON file (`~/.config/mission-control-bridge/bridge.json`, or `BRIDGE_CONFIG_FILE`), with environment variables taking precedence. The token, pairing store, bind address and push settings stay environment-only, and a malformed or unknown setting stops startup. `settings.py` must now be deployed beside `bridge.py`.

- Web and native apps compare the bridge's `protocol_version` with the version they were built for on every health check, and show a plain-language notice when the bridge is older (or reports no version) or newer. They warn and keep working; nothing is blocked.

- Prettier configuration (`.prettierrc.json`: single quotes, matching the existing code) with `pnpm format` and `pnpm format:check`; CI checks formatting. The Replit-generated packages, Markdown and YAML are excluded in `.prettierignore`. The eight densely written app files (including `App.tsx`) were formatted in a follow-up, formatting only, and that commit is listed in `.git-blame-ignore-revs`.

- Bridge: `/api/health` reports `protocol_version` (1) so clients can detect a bridge older or newer than the contract they were built for. Clients do not enforce it yet.
- `LICENSE` (MIT, matching `package.json`). ESLint for the app (`pnpm lint`), run in CI.

- Repository created from the template.
- Mission Control seed: universal architecture (v0.3), technical discovery checklist, and Phase -1 discovery report in `docs/`; monorepo structure (`app/`, `bridge/`, `shared/contracts/`).
- Template instantiated for the node-typescript stack: project README, CODEOWNERS, Dependabot pruned to existing manifests, CodeQL covers JavaScript/TypeScript, Qlty stack plugins appended.

### Changed

- `orval` (API client generator) updated from 8.41 to 8.53, and the generated API clients regenerated with it (they had last been generated with orval 8.5.3). `codegen` now formats its own output with the repository's Prettier, and the generated code is covered by the format check.
- Dependency updates that Dependabot proposed but could not land: `@radix-ui/react-context-menu`, `react-progress`, `react-scroll-area`, `react-slider`, `react-hook-form`, `framer-motion` 15, `date-fns` 4 (mockup sandbox), and `pino-http` 11 with `pino` 10 (API server, which the Replit deployment runs). `react-resizable-panels` 4 is deliberately not taken and is ignored in `dependabot.yml`.
- `.github/SECURITY.md` names GitHub private vulnerability reporting as the contact channel and states supported versions; README, `replit.md` and the delivery status page describe the native apps, the checks and the release flow as they are now.
- iOS release flow: a TestFlight release now starts only from an `ios-v<version>` tag on a commit that is on `main`, checked by `ios/scripts/release-guard.sh`; the `release-testflight` branch no longer triggers anything. The upload job runs in the `testflight` environment, one at a time, and a new job records each release as a GitHub pre-release with version, build number and commit.
- iOS CI determinism: `ios.yml` runs iPhone tests, iPad tests and the simulator builds as separate jobs; each test job waits for its simulator to finish booting and uploads the xcodebuild log and result bundle; XcodeGen is a pinned, checksum-verified release instead of the current Homebrew version; the failure-summary logic lives once in `ios/scripts/`. Unit tests use an in-memory `UserDefaults` instead of throwaway suites backed by the simulator's preferences service, which had stalled tests past their time allowance.
- CI pipeline trust: actions in `ci.yml` and `ios.yml` pinned to commit SHAs; `ios.yml` gains read-only permissions, job timeouts and concurrency; CodeQL now analyses Python and JavaScript/TypeScript as well as workflow files; Dependabot npm updates run from the workspace root only; Node and pnpm versions pinned in `.node-version` and `packageManager`.

### Fixed

- iOS app: the Office floor no longer moves under a drag, pinch or double-tap, so a swipe that starts on it scrolls the page. The "Reset view" button is gone because there is nothing left to reset.
- iOS app: in Overview's "Current board" section, each feed's status sits beside its name and its message starts under the name, so the three rows line up.
- `bridge/deploy-bridge.ps1`, from its first run on the host: the compile check no longer fails falsely under Windows PowerShell 5.1; the script finds its own folder when started with a relative path; `-Restart` finds a task that starts the bridge through a launcher, and `-TaskName` names the task outright.
- iOS release: the archive step gave the app's provisioning profile to every target, so it failed on the embedded notification service extension (first seen on the first tagged release, `ios-v0.1.0-1`). Each target now takes its own profile, and the release job prints each installed profile's name, app ID, push entitlement and expiry.
- Web app display, found by walking every screen in a browser: the sidebar name no longer wraps mid-phrase; a task card inside an agent group on the Work board is drawn as one card; opening a screen from a link starts at the top instead of keeping the previous scroll position (Back and Forward still return to where you were); the Demo banner is opaque so text no longer shows through it.
- Git now ignores worktree folders at the repository root (`/*-worktree/`, `/.worktrees/`). In the Replit workspace an untracked worktree was being committed as a bare submodule link by the workspace's automatic commits.
- `pnpm format:check` no longer fails in the Replit workspace: Prettier now ignores the workspace's local agent folders and git worktrees, which hold older copies of the repository. Its tool caches (`.cache/`, `.config/`) are ignored as well.

- Documentation no longer calls `artifacts/api-server` unused: the Replit deployment builds and runs it in production. README, `replit.md`, the delivery status page and the `.prettierignore` comment are corrected.

- The four React hook dependency warnings in `app/src/App.tsx` are resolved without changing behaviour, and the lint step now allows no warnings.

- The Prettier ignore pattern `lib/` also matched `app/src/lib/`, leaving 21 product files out of the format check. Patterns are now anchored to the repository root and those files are formatted (formatting only; listed in `.git-blame-ignore-revs`).

- Bridge pairing probe no longer fails at random: the test-only QR decoder adapter required exactly one detected candidate, and about 1 in 600 pairing codes makes the detector report a phantom candidate beside the real one. It now requires exactly one candidate that decodes.
- `bridge/run-bridge.ps1` no longer shows as modified on a fresh clone (line endings normalized in the index).

### Security

- Vite updated to 7.3.8, which fixes a critical advisory on a network-exposed development server; `postcss-selector-parser` and `semver` raised to fixed releases through workspace overrides. `pnpm audit` reports no known vulnerabilities.

- Bridge: the shared token is accepted in the `X-Bridge-Token` header only; a token in a URL no longer authenticates on any route. The Phase 0 HTML page at `GET /` is removed. If the shared token was ever opened in a URL, rotate it.
- Bridge: `hermes kanban dispatch` is started directly, like the other verbs, with the executable resolved to an absolute path (`BRIDGE_HERMES_BIN` or `PATH`); nothing goes through a shell.
- Bridge: logs no longer record token lengths. An optional origin allowlist (`BRIDGE_ALLOWED_ORIGINS`) can replace the wildcard CORS origin.
