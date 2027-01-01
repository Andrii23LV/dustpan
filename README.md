<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/design/logo/wordmark-for-dark-background.svg">
    <img src="docs/design/logo/wordmark-for-light-background.svg" alt="Dustpan" height="72">
  </picture>
</h1>

A native macOS app that finds what a developer no longer needs, explains why, and removes only what you confirm.

![Overview: how much space can be freed and where](docs/images/overview.png)

## What it finds

| Section | What | When it is suggested |
|---|---|---|
| Development | Git worktrees | Clean, everything pushed, no changes for 14 days |
| | `node_modules`, `.next`, `.turbo` | The project has a lockfile and hasn't changed for 30 days |
| | Caches: Xcode DerivedData, npm, pnpm, Yarn, pip, Homebrew and others | Always, unless a program is using them |
| Docker | Images and volumes | Not used by any container, even a stopped one |
| | Containers, build cache | Stopped; older than 30 days |
| Apps | Apps and their leftovers in `~/Library` | Not launched for 90 days |
| Files | Old files, installers, duplicates | Not used for 90 days, or an identical copy exists |
| | Sorting of Downloads | By your rules, then by file type |

The periods can be changed in the settings.

**Where the space goes**, under the disk bar in the overview, lists the project folders and `~/Library` by size, folder by folder. It only shows; nothing can be removed from there.

The overview also says how much space was really freed: what left the Trash, and what Docker deleted.

Scan everything at once, or only the section you are in. Each section shows when it was scanned. If you stop a scan, the earlier results come back.

## What it looks like

All screenshots show sample data.

| Old files, each with a reason | Sorting of Downloads |
|---|---|
| ![Old files with the reason for each one](docs/images/files.png) | ![Where every file from Downloads would go](docs/images/sorting.png) |

A look inside a folder before you remove it:

<img src="docs/images/preview.png" alt="Preview of a folder, the largest items first" width="600">

## What it promises

- Nothing is removed until you confirm the exact list.
- Files go to the Trash. You can put them back from History until you empty the Trash.
- Docker has no Trash. An image can be pulled or built again. Volumes can't be restored, so each one needs its own confirmation.
- Every action is written to a journal before it starts. If the journal doesn't work, nothing is removed.
- Each item is checked again right before the action. If it has changed, it is skipped and you see why.
- You can look at a file before you remove it: press Space. Nothing is downloaded or changed by that, and a file with secrets stays hidden until you agree.
- Passwords, SSH keys, mail, messages, and the Photos and Music libraries are never checked.
- No network requests of its own, no telemetry, no accounts, no administrator rights.

## Privacy

**Everything stays on your Mac.** Dustpan collects no data about you and sends nothing. No accounts, analytics, or ads. Your history is stored only here, and you can erase it.

- The history and the results of the last scans are in `~/Library/Application Support/Dustpan`. Only your account can read them. **Settings › Privacy** shows their size, opens the folder and erases them.
- One exception: a file from iCloud is downloaded by macOS, and only after you press the button.
- Docker is reached only on this Mac, through its own command.

[SECURITY.md](SECURITY.md) says how each of these is checked, what Dustpan can't protect you from, and how to report a problem.

## Build

You need macOS 26 or later and Xcode 27. There are no third-party dependencies.

```sh
git clone https://github.com/Andrii23LV/dustpan.git
cd dustpan
xcodebuild -project Dustpan.xcodeproj -scheme Dustpan -configuration Release -derivedDataPath build/dd.noindex build
open build/dd.noindex/Build/Products/Release
```

Then move `Dustpan.app` to Applications.

Without your own certificate the app is signed ad hoc. It works, but macOS forgets the access you granted after every build. A free Apple account is enough to avoid that: sign in to Xcode, then create `Config/Local.xcconfig` as described in `Config/Dustpan.xcconfig`.

The app isn't notarized. If you copy a build to another Mac, Gatekeeper will block it. Build it there from the source instead.

## Try it safely

Debug builds never change your files: they only show what they would do.

```sh
xcodebuild -project Dustpan.xcodeproj -scheme Dustpan -derivedDataPath build/dd.noindex build
build/dd.noindex/Build/Products/Debug/Dustpan.app/Contents/MacOS/Dustpan --demo
```

`--demo` works on sample files in a temporary folder with a Trash of its own.

## Terms

On the first launch Dustpan asks you to agree to its [terms of use](Dustpan/en.lproj/Terms.md) and scans nothing before that. [What Dustpan can access](Dustpan/en.lproj/Access.md) lists everything the app reads, runs and changes.

## Good to know

- Full Disk Access is optional. Without it some caches and app leftovers aren't visible.
- Caches are looked for in their usual places. If you moved one with an environment variable or a config file, Dustpan doesn't see it.
- Only the local Docker engine is supported. With a remote context the Docker section is off.
- Apps that need an administrator password can't be moved. Move them to the Trash in Finder.
- Files that are only in iCloud are never suggested, and are downloaded only when you ask for it in the details.
- The interface is in English and Ukrainian and follows the language of macOS.

## Development

```sh
swift test --package-path Packages/DustpanCore
xcodebuild -project Dustpan.xcodeproj -scheme Dustpan -derivedDataPath build/dd.noindex test
swift format lint --strict --recursive Dustpan DustpanTests Packages
```

Requirements, architecture and decisions are in [docs](docs), in Ukrainian. Each safety rule there has a test with the same ID.

## License

[MIT](LICENSE)
