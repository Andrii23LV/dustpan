# What Dustpan Can Access

The app scans nothing until you agree to the terms. macOS asks for permission to some folders separately, and you can take it back in System Settings at any time.

## What the app reads

- **The project folders you chose.** To find worktrees, `node_modules` and build output.
- **Downloads, Desktop and Documents.** To find old files and duplicates, and to sort Downloads. The app reads the contents of files to compare copies and to show the file you select.
- **iCloud Drive.** Only if you turn it on in the settings. Files that aren't on this Mac are downloaded only when you click “Download”.
- **Your Library folder (`~/Library`).** To find caches and what apps left behind.
- **Sizes in the project folders and `~/Library`.** To show where the space goes, only when you click “Count”. Private places such as Mail and Messages aren't opened.
- **App folders, launch items and Homebrew.** To find apps you don't use.
- **Spotlight dates.** To know when a file or an app was opened.
- **The list of running processes.** To leave alone what is being used now.

## Full Disk Access

Optional. The app works without it but doesn't see some caches and app leftovers.

## Which programs it runs

- `git`, to check projects and worktrees, to show the last commits and, once you confirm, to remove or restore a worktree.
- `docker`, to see images, containers and volumes and, once you confirm, to delete them. Only Docker on this Mac.
- `pkgutil` and `launchctl`, to learn what is already installed and runs in the background.
- `bsdtar`, to list the files in an archive you open. Nothing is unpacked.
- Docker Desktop, if you click “Start Docker Desktop”.

## What the app changes

Only what you confirm:

- moves files, folders and apps to the Trash;
- removes and restores worktrees;
- sorts files into folders;
- deletes Docker objects.

When you click “Download”, the app asks macOS to download the selected file from iCloud.

## What the app doesn't do

- It doesn't check passwords, SSH keys, mail, messages, or the Photos and Music libraries.
- It doesn't ask for administrator rights.
- It sends nothing to the network itself.
