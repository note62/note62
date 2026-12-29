# Instructions for developers (humans and agents)

Note62 is a native Markdown note-taking app for macOS and iOS. The design is in `docs/` (start with `docs/README.md`); the development plan and roles are in `docs/20-plan-vyvoje.md`.

## Language

English is the default language of the project.

- Code, identifiers, file names and code comments: **English**.
- Issue and PR descriptions, commit messages, and new or substantially rewritten documentation: **English**.
- Existing Czech text in `docs/` is not translated. Small edits to it may stay in Czech.
- UI texts go through localization, not hardcoded in code. English is the source language.

## Repository structure

Details in `docs/01-architektura.md`.

- `Apps/` – the `Note62-macOS` and `Note62-iOS` apps and extensions.
- `Packages/` – Swift packages (`VaultKit`, `MarkdownKit`, `IndexKit`, `EditorKit`, `PreviewKit`, `SyncKit`, `TasksKit`, `AgentKit`, `ThemeKit`, `SharedUI`). Dependencies point only downwards.
- `project.yml` – Xcode project definition for XcodeGen. The `.xcodeproj` is not committed.
- `docs/` – design and decisions (`docs/adr/`).

## Build and tests

Xcode is selected with an environment variable (`xcode-select` points to the Command Line Tools; do not switch it):

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

Via the `Makefile`:

- `make generate` – generates the Xcode project from `project.yml`.
- `make build-macos`, `make build-ios` – build the apps.
- `make test` – package tests.

The build is unsigned by default. Signed build: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (not committed), fill in your own `DEVELOPMENT_TEAM` and run `make build-macos SIGNING=`. Never commit the Team ID; the repository is public (see `docs/11-distribuce.md`).

An affected package can also be tested directly: `swift test --package-path Packages/<Package>`.

Lint and format (`brew install swiftlint swift-format`):

```sh
swiftlint lint
swift-format lint -r Apps Packages
```

Before a PR, the build of affected targets, the tests of affected packages and lint must pass. Attach the output to the PR description.

## Rules for developers

- Do only what is in the issue. Write extra ideas into the PR description (section "Out of scope").
- Touch only the files listed in the issue.
- Tests are part of every core change. No `TODO` without a link to an issue.
- Tests take temporary `UserDefaults` only from `TestDefaults` (SharedUI tests); they are in memory, so there is nothing to clean up (`cleanup()` only forgets the values). Custom `UserDefaults(suiteName:)` in tests is guarded by `scripts/check-test-defaults.sh`.
- Never start an app on the Mac somebody works on, neither directly nor through a script (`open`, `osascript`, the app binary): it takes the focus. Read a script before running it. If a check in the running app is really necessary, stop, say what would start, why and for how long, and wait for an explicit yes of the owner; it is valid for one run only. `scripts/check-window-bars.sh` refuses to start without it.
- When a change alters behavior described in `docs/`, update the document in the same PR.
- Do not add dependencies beyond those in the design (`docs/11-distribuce.md`) without mentioning it in the PR. Do not change the repository rules.
- If you do not know (unclear task, conflict with the design), stop and describe the question instead of guessing.
- Containers via Podman (Docker-compatible commands).
- Controls (buttons, menus, toggles, links) only according to the rules in `docs/09-gui.md`, section "Ovládací prvky" (Controls); no custom styles and no links instead of buttons.
- Icons only from Lucide via the `AppIcon` enum (`IconKit`), no SF Symbols or other sets (see `docs/adr/0011-ikony-lucide.md`).

## Branches and PRs

- Never commit directly to `main`. Work in an isolated git worktree on a branch from the current `origin/main`.
- Before the first review and before every Codex round, merge `origin/main` (merge, not rebase) and re-verify the build and tests. After Codex approval only on a conflict (see `docs/20-plan-vyvoje.md`).
- Branch name: `feat/<issue-number>-<description>`, `infra/<issue-number>-<description>`, `proto/<issue-number>-<description>`.
- Small commits with an English message in the imperative mood.
- PR: title after the issue, description following the template (`.github/pull_request_template.md`): what and why, how verified, out of scope, `Closes #N`.

## Review and merge

- Before a PR is opened, the change goes through the first review (agent `agentic-dev:reviewer`). Codex gets the PR only after it approves.
- Codex review is requested with the comment `@codex review` and watched by the agent `agentic-dev:codex-watcher` (limits below). Fix comments by pushing to the same branch and reply on the comment. If you disagree with a comment, argue your reasons in a reply to it.
- **The developer does not merge.** Squash-merge and branch deletion are done by the orchestrator after Codex approval and green CI.

## Agentic dev

Development is driven by the plugin [`agentic-dev`](https://github.com/jvaclavovic/agentic-dev): the orchestrator follows the skill `agentic-dev:coordinator`, developers follow `agentic-dev:feature-worker`. The process and roles are in `docs/20-plan-vyvoje.md`. Values for this project:

| Setting | Value |
| --- | --- |
| Build | `make generate`, then `make build-macos` / `make build-ios` (affected targets only) |
| Tests | `swift test --package-path Packages/<Package>` for affected packages; everything `make test` |
| Lint | `swiftlint lint` and `swift-format lint -r Apps Packages` |
| Local time limit | build 20 min, tests of one package 15 min, lint 5 min |
| CI workflow | `CI` (`.github/workflows/ci.yml`) |
| Concurrent developers | at most 4 |
| Concurrent CI runs with macOS | at most 2 – one run has one macOS job, GitHub Free runs at most 5 concurrent macOS jobs, one stays for CI on `main` and two for the quick macOS compile of pull requests, and with more GitHub cancels waiting macOS jobs after 15 minutes. PR CI starts by itself on push; the limit applies only to manual runs |
| PR size cap | ~800 added lines, larger issues are split |
| First review | at most 2 rounds of fixes |
| Codex | acknowledgement within 5 min, result within 20 min, at most 3 rounds with findings |
| CI | queue 15 min, run 75 min (the macOS job has `timeout-minutes: 60`) |
