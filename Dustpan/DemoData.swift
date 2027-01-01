#if DEBUG
    import AppKit
    import DustpanExecution
    import DustpanModel
    import DustpanPreview
    import DustpanSystem
    import Foundation

    /// `--demo` opens the app with its own files in a temporary folder.
    /// They really move to a "Trash" in the same folder and back, so undo can be tried by hand. Nothing else is touched.
    nonisolated enum DemoData {
        /// - Parameter pause: how long every item takes, to see the progress.
        static func workspace(folder: URL = temporaryFolder(), pause: Duration = .zero) throws -> Workspace {
            let homeURL = folder.appending(path: "home")
            try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
            guard let home = ResolvedPath.follow(homeURL.path) else { throw POSIXError(.ENOENT) }
            let docker = try DemoDocker(at: folder.appending(path: "docker").path)
            var preferences = Preferences()
            preferences.projectFolders = [home + "/Work"]
            // `--terms` starts with the consent screen.
            preferences.acceptedTerms =
                ProcessInfo.processInfo.arguments.contains("--terms") ? 0 : TermsDocument.version
            return Workspace(
                home: home,
                folder: folder,
                trashFolders: [home + "/.Trash"],
                isDryRun: false,
                preferences: PreferencesStore(preferences),
                isDemo: true,
                docker: docker.executable,
                confirms: { item in
                    // The samples of the history are not something a scanner finds.
                    if item.path.hasPrefix(home + "/Samples/") { return true }
                    if pause > .zero { try? await Task.sleep(for: pause) }
                    return nil
                }
            )
        }

        /// What `--demo` shows: sample projects, caches and worktrees.
        static func start(pause: Duration) throws -> Workspace {
            let workspace = try workspace(pause: pause)
            try DemoHome.make(at: workspace.home)
            try DemoDocker(at: workspace.folder.appending(path: "docker").path).fill()
            return workspace
        }

        /// `--preview cloudOnly` shows a state that needs iCloud or a closed door.
        @MainActor static var preview: PreviewContent? {
            let arguments = ProcessInfo.processInfo.arguments
            guard AppMode.isDemo, let index = arguments.firstIndex(of: "--preview"), index + 1 < arguments.count
            else { return nil }
            return switch arguments[index + 1] {
            case "cloudOnly": .unavailable(.cloudOnly)
            case "changed": .unavailable(.changed)
            case "missing": .unavailable(.missing)
            case "noAccess": .unavailable(.noAccess)
            case "tooLarge": .unavailable(.tooLarge)
            case "damaged": .unavailable(.damaged)
            case "web":
                .text(
                    "<h1>Report</h1>\n<script src=\"https://example.com/a.js\"></script>\n",
                    isCut: false,
                    isWeb: true
                )
            case "address": .address("https://example.com/report")
            case "secret": .secret(variables: ["API_KEY", "DATABASE_URL"])
            default: nil
            }
        }

        /// `--demo --steps scan,development,cleanUp` brings the app to a screen, for screenshots.
        @MainActor static func play(
            _ cleaning: CleaningModel,
            _ history: HistoryModel,
            _ docker: DockerModel,
            files: CleaningModel,
            apps: CleaningModel,
            sorting: SortingModel,
            space: SpaceModel,
            scans: Scans,
            cleanup: Cleanup,
            openSettings: () -> Void,
            openWindow: (String) -> Void,
            select: (AppSection) -> Void
        )
            async
        {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "--steps"), index + 1 < arguments.count else { return }
            for step in arguments[index + 1].split(separator: ",") {
                switch step {
                case "scan":
                    scans.all()
                    while cleaning.isScanning || docker.isBusy || files.isScanning || apps.isScanning
                        || sorting.isPlanning
                    { try? await Task.sleep(for: .milliseconds(20)) }
                case "map":
                    space.isShown = true
                    space.start()
                    while space.isCounting { try? await Task.sleep(for: .milliseconds(20)) }
                case "mapStart": space.isShown = true
                case "mapOpen": space.open(space.rows.first { space.canOpen($0) }?.id)
                case "mapLibrary":
                    space.open(space.rows.first { space.path(of: $0.id)?.hasSuffix("/Library") == true }?.id)
                case "large":
                    for window in NSApp.windows where window.frame.height > 300 {
                        window.setContentSize(NSSize(width: 1280, height: 860))
                    }
                case "small":
                    for window in NSApp.windows where window.frame.height > 300 {
                        window.setContentSize(NSSize(width: 860, height: 560))
                    }
                case "pause": try? await Task.sleep(for: .seconds(1))
                case "startScan": scans.all()
                case "scanApps":
                    apps.scan()
                    while apps.isScanning { try? await Task.sleep(for: .milliseconds(20)) }
                case "welcome": cleaning.preferences.projectFolders = nil
                case "worktrees": cleaning.findings.filter { $0.kind == .worktree }.forEach(cleaning.toggle)
                case "focus": cleaning.focused = cleaning.rows(of: .worktrees).first?.id
                case "blocked": cleaning.focused = cleaning.findings.first { !$0.canBeRemoved }?.id
                case "settings": openSettings()
                case "privacy":
                    // The last tab of the settings.
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let tab = NSApp.windows.compactMap({ $0.toolbar?.items.last }).last,
                        let action = tab.action
                    else { continue }
                    NSApp.sendAction(action, to: tab.target, from: tab)
                case "access": openWindow(TermsDocument.access.rawValue)
                case "terms": openWindow(TermsDocument.terms.rawValue)
                case "keyboard":
                    // The selected row looks different when the list has the keyboard focus.
                    try? await Task.sleep(for: .milliseconds(200))
                    for window in NSApp.windows {
                        let table = window.contentView?.descendants.first {
                            ($0 as? NSTableView)?.selectedRow ?? -1 >= 0
                        }
                        if let table { window.makeFirstResponder(table) }
                    }
                case "space", "escape", "up", "down", "return":
                    let keys: [Substring: (code: UInt16, text: String)] = [
                        "space": (49, " "), "escape": (53, "\u{1B}"), "up": (126, "\u{F700}"),
                        "down": (125, "\u{F701}"), "return": (36, "\r"),
                    ]
                    guard let key = keys[step], let window = NSApp.keyWindow else { continue }
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        let event = NSEvent.keyEvent(
                            with: type,
                            location: .zero,
                            modifierFlags: ["up", "down"].contains(step) ? [.function, .numericPad] : [],
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber,
                            context: nil,
                            characters: key.text,
                            charactersIgnoringModifiers: key.text,
                            isARepeat: false,
                            keyCode: key.code
                        )
                        if let event { NSApp.postEvent(event, atStart: false) }
                    }
                    try? await Task.sleep(for: .milliseconds(700))
                case "scrollDown":
                    // What scrolls must not go under the title bar.
                    for view in NSApp.keyWindow?.contentView?.descendants ?? [] {
                        guard let scroll = view as? NSScrollView else { continue }
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY + 90))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                case "change":
                    for finding in cleaning.chosen.prefix(1) {
                        FileManager.default.createFile(atPath: finding.id + "/new.txt", contents: nil)
                    }
                case "confirm": cleaning.isConfirming = true
                case "cleanUp":
                    cleaning.clean(with: history)
                    while cleaning.isCleaning { try? await Task.sleep(for: .milliseconds(20)) }
                case "pick":
                    docker.rows.filter { [.buildCache, .untaggedImages].contains($0.id) }.forEach(docker.toggle)
                case "pickAll": docker.rows.forEach(docker.toggle)
                case "confirmDocker": docker.confirmSelection()
                case "confirmVolume":
                    docker.confirm(Array(docker.volumes.prefix(1)))
                case "confirmVolumes":
                    docker.confirm(docker.volumes.filter { $0.id == .unnamedVolumes })
                case "delete":
                    docker.confirmSelection()
                    guard let confirmation = docker.confirmation else { continue }
                    docker.confirmation = nil
                    docker.delete(confirmation, with: history)
                    while docker.isBusy { try? await Task.sleep(for: .milliseconds(20)) }
                case "dockerOff":
                    let folder = URL(filePath: cleaning.workspace.docker ?? "").deletingLastPathComponent()
                    FileManager.default.createFile(atPath: folder.appending(path: "off").path, contents: nil)
                    docker.scan()
                case "expandHistory": history.expanded = Set(history.operations.map(\.id))
                case "focusHistory": history.focused = history.shownRows.first { $0.kind == .file }?.id
                case "previewHistory": history.focusedRow.map(history.preview)
                case "keepLast": files.focusedFinding.map { files.keep($0.items.last!, in: $0) }
                case "selectAll": for list in [cleaning, files, apps, docker] as [any CheckList] { list.selectAll() }
                case "clearHistory": await history.erase([cleaning, files, apps], docker)
                case "searchNothing": history.search = "zzz"
                case "find": for list in [cleaning, files, apps, docker] as [any Searchable] { list.search = "web" }
                case "offer": cleanup.isConfirming = true
                case "cleanOffer", "startCleanOffer":
                    cleanup.clean(with: history)
                    while step == "cleanOffer", cleanup.isCleaning { try? await Task.sleep(for: .milliseconds(20)) }
                case "byName": for list in [cleaning, files, apps] { list.order = .name }
                case "findNothing":
                    for list in [cleaning, files, apps, docker] as [any Searchable] { list.search = "zzz" }
                case "duplicates": files.group = .duplicates
                case "sorting": sorting.isShown = true
                case "sort":
                    sorting.sort(with: history)
                    while sorting.isSorting || sorting.isPlanning { try? await Task.sleep(for: .milliseconds(20)) }
                case "rules":
                    let downloads = cleaning.workspace.home + "/Downloads"
                    files.preferences.sortRules = [
                        SortRule(
                            name: "Invoices",
                            conditions: [.nameContains("invoice")],
                            folder: downloads + "/Finance"
                        ),
                        SortRule(
                            name: "Calls",
                            conditions: [.fileExtension("m4a, mp3"), .olderThan(days: 7)],
                            folder: downloads + "/Calls",
                            isEnabled: false
                        ),
                    ]
                    // The plan follows the rules, a moment later.
                    try? await Task.sleep(for: .milliseconds(50))
                    while sorting.isPlanning { try? await Task.sleep(for: .milliseconds(20)) }
                case "editRule": sorting.edited = files.preferences.sortRules.first
                case "focusFile": files.focused = files.rows.first?.id
                case "focusLastFile": files.focused = files.rows.last?.id
                case "preview": files.focusedFinding.map(files.preview)
                case "focusFolder": files.focused = files.rows.first { $0.kind == .folder }?.id
                case "focusArchive": files.focused = files.rows.first { $0.name.hasSuffix(".zip") }?.id
                case "focusApp": apps.focused = apps.rows.first?.id
                case "previewApp": apps.focusedFinding.map(apps.preview)
                case "focusImage": docker.focused = docker.rows.first { $0.items[0].tags.count > 1 }?.id
                case "focusUntagged": docker.focused = .untaggedImages
                case "focusVolume": docker.focused = docker.volumes.first?.id
                case "previewDocker": docker.focusedRow.map(docker.preview)
                case "previewNext": files.moveFocus(by: 1)
                case "previewProject": cleaning.focusedFinding.map(cleaning.preview)
                case "hideDetails": files.showsDetails = false
                case "cask": apps.focused = apps.rows.first { $0.app?.cask != nil }?.id
                case "pickFiles": files.rows.prefix(2).forEach(files.toggle)
                case "confirmFiles": files.isConfirming = true
                case "trashFiles":
                    files.clean(with: history)
                    while files.isCleaning { try? await Task.sleep(for: .milliseconds(20)) }
                case "pickApps":
                    apps.focused = apps.rows.first?.id
                    if let app = apps.rows.first { apps.leftovers(of: app).prefix(1).forEach(apps.toggle) }
                case "confirmApps": apps.isConfirming = true
                case "trashApps":
                    apps.clean(with: history)
                    while apps.isCleaning { try? await Task.sleep(for: .milliseconds(20)) }
                case "putBack": await history.restore(history.operations.first?.entries ?? [])
                // A script that got here did not fail on the way.
                case "quit": NSApp.terminate(nil)
                case "startCleanUp": cleaning.clean(with: history)
                default: if let section = AppSection(rawValue: String(step)) { select(section) }
                }
            }
        }

        static func temporaryFolder() -> URL {
            .temporaryDirectory.appending(path: "dustpan-demo-\(UUID().uuidString)")
        }

        /// Three operations, one of which cannot go back without a decision.
        static func fill(_ executor: Executor, home: String) async throws {
            func item(_ path: String, _ kind: ItemKind, _ size: Int64, _ reason: Reason) throws -> Item {
                let url = URL(filePath: home + "/Samples/" + path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if kind == .nodeModules {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                } else {
                    try Data("Dustpan demo".utf8).write(to: url)
                }
                guard let resolved = ResolvedPath.resolve(url.path) else { throw POSIXError(.ENOENT) }
                return Item(
                    kind: kind,
                    path: resolved,
                    size: size,
                    guaranteedSize: size,
                    identity: try FileStatus(path: resolved).identity,
                    reason: reason
                )
            }
            let modules = try ["web-client", "api", "landing", "admin"].map {
                try item("\($0)/node_modules", .nodeModules, 780_000_000, .projectInactive(days: 64))
            }
            _ = try await executor.trash(modules)
            _ = try await executor.trash([try item("Desktop/screen.mov", .file, 900_000_000, .notOpened(days: 133))])
            let conflict = try item("Downloads/report.pdf", .file, 2_400_000, .notOpened(days: 143))
            _ = try await executor.trash([
                conflict, try item("Documents/notes.txt", .file, 12_000, .notOpened(days: 98)),
            ])
            // Now something else is at the place of report.pdf.
            _ = try item("Downloads/report.pdf", .file, 0, .notOpened(days: 0))
        }
    }

    extension NSView {
        fileprivate var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
    }
#endif
