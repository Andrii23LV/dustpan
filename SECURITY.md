# Security and privacy

Everything stays on your Mac. Dustpan collects no data about you and sends nothing. No accounts, analytics, or ads.

This page says what the app does to protect your files, how each claim is checked, and what it can't protect you from. The IDs are requirements in [docs/spec.md](docs/spec.md); each one has an automated test with the same ID. The project's own checks are not an independent audit.

## Report a problem

Please don't open a public issue. On GitHub, open the **Security** tab and choose **Report a vulnerability**. Say which version you use, what you did, and what happened. Don't attach your real history or files: names in them may be private.

Fixes are made for the latest version only.

## Your data

| What | Where | How long |
|---|---|---|
| History: what was moved or deleted, from where, when, and the result | `~/Library/Application Support/Dustpan/history.sqlite` | 180 days, or as you choose |
| Results of the last scans: names, places and sizes | `last-*.json` in the same folder | Until the next scan ends. If Docker is off, its last list stays |
| Settings: project folders, exclusions, sorting rules, when you agreed to the terms | macOS settings of the app | Until you change them |

- Only your account can read the history and the results (`SAFE-024`).
- **Settings › Privacy** shows how much is stored, opens the folder in Finder, and erases the history together with the saved results. After that, names don't stay in Dustpan's files (`SAFE-024`), but Dustpan can no longer put anything back. Copies may remain in Time Machine backups and in snapshots made by macOS.
- Contents of files are never written to the history, exports or logs (`PRV-SAFE-006`).
- macOS keeps its own cache of thumbnails. Dustpan doesn't ask it for thumbnails of files that look like secrets (`PRV-SAFE-004`).

## The network

Dustpan has no code that can reach the network. A test looks for every such system interface in the sources (`PERF-008`).

- **Docker.** Dustpan starts the `docker` command, which talks to Docker on this Mac through a local socket. Any other address is refused (`FR-201`). Dustpan never pulls images.
- **Git.** Dustpan doesn't let `git` fetch anything. Commands that change a worktree run in a macOS sandbox without a network (`PERF-008`).
- **iCloud.** A file that is only in iCloud is downloaded by macOS, and only after you press the button (`PRV-SAFE-003`).
- **Previews.** Web pages, SVG and web links are shown as text, because the macOS preview would load what they link to (`PRV-SAFE-007`).

You can check it yourself. This runs the demo while macOS blocks the network for it and for everything it starts. Only sockets inside this Mac are left, because Docker needs one:

```sh
sandbox-exec -p '(version 1)(allow default)(deny network*)(allow network* (local unix-socket) (remote unix-socket))(deny network* (remote unix-socket (path-literal "/private/var/run/mDNSResponder")))' \
  build/dd.noindex/Build/Products/Debug/Dustpan.app/Contents/MacOS/Dustpan --demo
```

## Your files

- Nothing is removed until you confirm the exact list. Each item is checked again right before the action (`SAFE-004`).
- Only one module can change the disk (`SAFE-001`). It refuses protected places, whatever the rest of the app says (`SAFE-005`).
- The intent is written to the journal before the action. No journal, no action (`SAFE-002`).
- Existing files are never overwritten (`SAFE-017`). Moves don't pass through symbolic links, even if a folder is swapped at the last moment (`SAFE-021`).
- The history isn't trusted when something is put back: a changed record can't write into a protected place (`SAFE-020`).

## Files from other people

- Dustpan starts no programs that a repository names in its settings: hooks, filters and others (`SAFE-019`).
- Damaged or hostile files don't stop a scan (`SAFE-022`).
- Hidden characters in names are shown, so a name can't pretend to be another one (`SAFE-023`).

## The app

No third-party code and no administrator rights. Release builds use the Hardened Runtime without exceptions (`SAFE-025`). The app isn't notarized: build it from the source.

## What Dustpan can't protect you from

- **Programs that already run under your account.** They can read and change the same files as you, including Dustpan's own, or replace a file while you look at it.
- **Wrong suggestions.** Read the list before you confirm, and keep a backup.
- **Docker.** What is deleted there can't be put back.
- **Bugs in macOS**, which reads files for previews and thumbnails.

The full list of threats, fixes, tests and accepted risks is in the [threat model](docs/threat-model.md), in Ukrainian.
