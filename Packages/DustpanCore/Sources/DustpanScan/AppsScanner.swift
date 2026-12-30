import DustpanModel
import DustpanSystem
import Foundation

/// Apps nobody has started for a long time, and what they keep in Library. Only reads.
public struct AppsScanner: Sendable {
    let settings: ScanSettings
    let now: Date
    let lastUse: @Sendable (String) -> Date?
    let appFolders: [String]
    let caskrooms: [String]
    let launchFolders: [String]
    /// Without Full Disk Access macOS would ask the user about every container.
    let isLoaded: @Sendable (_ label: String, _ isDaemon: Bool) -> Bool
    let seesContainers: Bool
    /// In a dry run the app stays, and its leftovers are still shown.
    let isDryRun: Bool

    public init(_ settings: ScanSettings, isDryRun: Bool) {
        self.init(settings, isDryRun: isDryRun, lastUse: { FileDates.lastUse(of: $0) })
    }

    /// For the demo: only its own apps, whose dates of change stand for the last launch.
    public static func trustingChangeDates(_ settings: ScanSettings) -> AppsScanner {
        AppsScanner(
            settings,
            lastUse: { FileDates(of: $0).changed },
            appFolders: [settings.home + "/Applications"],
            caskrooms: [settings.home + "/Caskroom"],
            launchFolders: [settings.home + "/Library/LaunchAgents"],
            isLoaded: { _, _ in true },
            seesContainers: true
        )
    }

    package init(
        _ settings: ScanSettings,
        isDryRun: Bool = false,
        now: Date = .now,
        lastUse: @escaping @Sendable (String) -> Date?,
        appFolders: [String]? = nil,
        caskrooms: [String] = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"],
        launchFolders: [String]? = nil,
        isLoaded: @escaping @Sendable (_ label: String, _ isDaemon: Bool) -> Bool = AppsScanner.isLoaded,
        seesContainers: Bool = FullDiskAccess.isGranted
    ) {
        self.settings = settings
        self.isDryRun = isDryRun
        self.now = now
        self.lastUse = lastUse
        self.appFolders = appFolders ?? ["/Applications", settings.home + "/Applications"]
        self.caskrooms = caskrooms
        self.launchFolders =
            launchFolders
            ?? ["/Library/LaunchAgents", "/Library/LaunchDaemons", settings.home + "/Library/LaunchAgents"]
        self.isLoaded = isLoaded
        self.seesContainers = seesContainers
    }

    public func scan() -> AsyncStream<ScanEvent> {
        AsyncStream { continuation in
            let task = Task {
                await run { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ send: @Sendable (ScanEvent) -> Void) async {
        let installed = InstalledApps(in: appFolders, places: settings.places)
        for folder in installed.unreadable { send(.unreadable(folder)) }
        let processes = RunningProcesses()
        let background = backgroundItems()
        let casks = casks()
        for app in installed.apps where !app.isProtected {
            guard !Task.isCancelled else { return }
            send(.checking(app.path))
            guard let reason = reason(for: app) else { continue }
            do {
                let usage = try await DiskUsage.measure(app.path)
                let item = Item(
                    kind: .app,
                    path: app.path,
                    size: usage.size,
                    guaranteedSize: usage.guaranteedSize,
                    identity: try FileStatus(path: app.path).identity,
                    reason: reason
                )
                let finding = Finding(
                    name: app.name,
                    items: [item],
                    blockers: blockers(of: app, processes, background),
                    app: Finding.App(bundleID: app.bundleID, lastLaunch: lastUse(app.path), cask: casks[app.path])
                )
                send(.finding(finding))
            } catch {
                if !Task.isCancelled { send(.unreadable(app.path)) }
                continue
            }
            // Another copy of the app still needs them.
            guard let bundleID = app.bundleID, installed.apps.count(where: { $0.bundleID == bundleID }) == 1
            else { continue }
            for path in leftovers(of: bundleID) {
                guard let finding = try? await leftover(path, bundleID, app) else { continue }
                send(.finding(finding))
            }
        }
    }

    // MARK: Apps

    /// An unknown date suggests nothing by itself: such apps are only listed (FR-401).
    private func reason(for app: InstalledApps.App) -> Reason? {
        guard app.bundleID == nil || app.bundleID != Bundle.main.bundleIdentifier else { return nil }
        guard let date = lastUse(app.path) else { return .launchUnknown }
        guard let days = Age.days(since: date, now: now), days >= settings.thresholds.files else { return nil }
        return .notLaunched(days: days)
    }

    private func blockers(
        of app: InstalledApps.App,
        _ processes: RunningProcesses,
        _ background: [BackgroundItem]
    ) -> [Blocker] {
        if processes.user(of: app.path) != nil { return [.inUse(by: app.name)] }
        // Turned off in System Settings, the item leaves its file behind.
        let isActive = background.contains { $0.belongs(to: app) && isLoaded($0.label, $0.isDaemon) }
        return isActive ? [.backgroundItem] : []
    }

    /// Whether launchd knows the item now. Without a clear "no" it does.
    package static func isLoaded(_ label: String, isDaemon: Bool) -> Bool {
        guard !label.isEmpty else { return true }
        // An agent lives in the session or, with the type Background, next to it.
        let domains = isDaemon ? ["system"] : ["gui/\(getuid())", "user/\(getuid())"]
        // 113: there is no such service.
        return domains.contains { domain in
            let arguments = ["print", domain + "/" + label]
            return (try? Command("/bin/launchctl").run(arguments, accepting: [0, 113]).status) != 113
        }
    }

    /// Something launchd starts by itself.
    private struct BackgroundItem {
        var label: String
        var isDaemon: Bool
        var programs: [String]
        var bundleIDs: [String]

        func belongs(to app: InstalledApps.App) -> Bool {
            if programs.contains(where: { $0.hasPrefix(app.path + "/") }) { return true }
            guard let id = app.bundleID else { return false }
            return bundleIDs.contains(id) || label == id || label.hasPrefix(id + ".")
        }
    }

    private func backgroundItems() -> [BackgroundItem] {
        launchFolders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap { name in
                guard name.hasSuffix(".plist"), let data = try? Data(contentsOf: URL(filePath: folder + "/" + name)),
                    let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return nil }
                let arguments = list["ProgramArguments"] as? [String] ?? []
                let ids = list["AssociatedBundleIdentifiers"]
                return BackgroundItem(
                    label: list["Label"] as? String ?? "",
                    isDaemon: folder.hasSuffix("Daemons"),
                    programs: arguments + [list["Program"] as? String].compactMap(\.self),
                    bundleIDs: ids as? [String] ?? [ids as? String].compactMap(\.self)
                )
            }
        }
    }

    /// The path of an app and the Homebrew cask it came from. Homebrew keeps a link to every app it installs.
    private func casks() -> [String: String] {
        let files = FileManager.default
        var result: [String: String] = [:]
        for room in caskrooms {
            for cask in (try? files.contentsOfDirectory(atPath: room)) ?? [] {
                for version in (try? files.contentsOfDirectory(atPath: "\(room)/\(cask)")) ?? []
                where !version.hasPrefix(".") {
                    let folder = "\(room)/\(cask)/\(version)"
                    for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".app") {
                        guard let target = try? files.destinationOfSymbolicLink(atPath: "\(folder)/\(name)")
                        else { continue }
                        result[target] = cask
                    }
                }
            }
        }
        return result
    }

    // MARK: Leftovers

    /// Only names made of the exact bundle ID (FR-430).
    private func leftovers(of bundleID: String) -> [String] {
        ProtectedPlaces.leftoverFolders.filter { $0 != "Containers" || seesContainers }
            .flatMap { folder in
                let path = settings.home + "/Library/\(folder)/\(bundleID)"
                return switch folder {
                case "Preferences": [path + ".plist"]
                case "Saved Application State": [path + ".savedState"]
                case "HTTPStorages": [path, path + ".binarycookies"]
                default: [path]
                }
            }
            .filter { !settings.places.contains($0) && (try? FileStatus(path: $0)) != nil }
    }

    private func leftover(_ path: String, _ bundleID: String, _ app: InstalledApps.App) async throws -> Finding? {
        let status = try FileStatus(path: path)
        let usage = try await DiskUsage.measure(path)
        guard usage.unreadable == 0, usage.cloudOnly == 0 else { return nil }
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let item = Item(
            kind: status.isFolder ? .folder : .file,
            path: path,
            size: usage.size,
            guaranteedSize: usage.guaranteedSize,
            identity: status.identity,
            reason: .leftover(bundleID: bundleID, app: app.path)
        )
        return Finding(name: folder, items: [item])
    }

    // MARK: Right before the action

    /// The same rules again (SAFE-004).
    public func isStillValid(_ item: Item) async -> Bool {
        let installed = InstalledApps(in: appFolders, places: settings.places)
        let processes = RunningProcesses()
        switch item.reason {
        case .notLaunched, .launchUnknown:
            guard let app = installed.apps.first(where: { $0.path == item.path && !$0.isProtected }),
                reason(for: app) != nil
            else { return false }
            return blockers(of: app, processes, backgroundItems()).isEmpty
        case .leftover(let bundleID, let app):
            // The app goes first. Its settings stay with it when it could not be moved.
            return (isDryRun || (try? FileStatus(path: app)) == nil)
                && !installed.apps.contains { $0.bundleID == bundleID && $0.path != app }
                && leftovers(of: bundleID).contains(item.path) && processes.user(of: item.path) == nil
        default: return false
        }
    }
}
