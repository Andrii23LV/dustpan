# Dustpan

Native macOS app that finds files a developer no longer needs, explains why, and removes only what the user confirmed. Everything is logged; everything that can be undone, can be undone in one action.

macOS 26+, Swift 6, SwiftUI. No third-party dependencies.

## Read first

- `docs/spec.md`: requirements with IDs. The source of truth for behavior.
- `docs/design/DESIGN.md`: screens, states, texts in Ukrainian and English. Mockups are a guide, not pixels to copy.
- `docs/architecture.md`: modules, data flow, threat model.
- `docs/epics/file-preview-spec.md`: the preview, `PRV-*` requirements. `PRV-SAFE-*` rules need a test each, like `SAFE-*`.
- `docs/decisions/`: why things are the way they are.
- `docs/plan.md`: milestones and tasks. Work on one task at a time.
- `docs/local/`: private, git-ignored. Never quote it in public files, commits or tests.

## Commands

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

swift test --package-path Packages/DustpanCore          # core tests
swift test --package-path Packages/DustpanCore --filter SAFE
xcodebuild -project Dustpan.xcodeproj -scheme Dustpan -derivedDataPath build/dd.noindex build
xcodebuild -project Dustpan.xcodeproj -scheme Dustpan -derivedDataPath build/dd.noindex test
swift format lint --strict --recursive Dustpan DustpanTests Packages
```

Debug builds run in dry-run mode. `--live` turns real actions on; use it only with fixtures. `--demo` works on sample projects, caches and worktrees in a temporary folder with a Trash of its own. `--steps scan,development,confirm` brings the demo to a screen (see `DemoData.play`); put `--demo` last, then `--slow` if needed.

## Rules for working on this Mac

This is the owner's work machine with real data.

- Never delete or move the owner's real data. Test deletion and undo only on fixtures in a temporary folder.
- Never run `docker system prune`, `docker rmi`, `docker volume rm`, `git worktree remove` or `git worktree prune` on anything you did not create. Live Docker tests use only resources labeled `dustpan.test`.
- Do not create a GitHub repository or push without a direct request. Before that, check that `gh` acts as `Andrii23LV`.
- Do not add dependencies without permission.
- When an API or system behavior is in doubt, read the documentation or write a small experiment. Do not guess.

## Safety rules for the code

Each one is a `SAFE-*` requirement with a test. Write the test before the code.

1. Only `DustpanExecution` changes the disk. Scanners and UI never do.
2. The journal records the intent before the action and the result after it. No journal, no action.
3. Identity and reason are checked again right before each action. If anything changed, skip and explain.
4. Protected places (spec, section 4) are rejected by the executor, whatever the scanner says.
5. Symlinks are not followed, volumes are not crossed, packages are one item, iCloud-only files are not downloaded.
6. Only things that restore themselves may be preselected: `node_modules`, build output, caches.
7. One failure does not stop the rest and is never hidden.
8. External commands: absolute path, argument array, no shell, timeout, clean environment.
9. Never overwrite an existing file. Use `renamex_np` with `RENAME_EXCL`.
10. No root.
11. A missing date is never a reason to suggest something.

## Conventions

- Code, comments, commits and README are in English. The rest of `docs/` is in Ukrainian.
- The core returns data (`Reason`, `Blocker`), not text. All UI text lives in the String Catalog, in both languages.
- System components and semantic colors only. No hex values in code; the custom colors live in the Asset Catalog.
- Small commits, one task each. Put the requirement ID in the test function name, for example ``@Test func `SAFE-016 nested worktree blocks removal`()``. `--filter` matches function names only, not `@Test("…")` titles.
- If a decision changes, update the spec first and tell the owner.
- A milestone is done when the build has no warnings, tests pass, acceptance criteria are checked and `docs/` match the code. Then report and stop.
