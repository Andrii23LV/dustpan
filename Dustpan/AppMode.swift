import AppKit
import DustpanExecution
import DustpanModel
import DustpanScan
import DustpanSystem

enum AppMode {
    /// A debug build only shows what it would do, unless it was started with `--live` (SAFE-014).
    static func isDryRun(isDebug: Bool, arguments: [String]) -> Bool {
        isDebug && !arguments.contains("--live")
    }

    #if DEBUG
        static let isDebug = true
        static let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")
    #else
        static let isDebug = false
        static let isDemo = false
    #endif

    static let isDryRun = isDryRun(isDebug: isDebug, arguments: ProcessInfo.processInfo.arguments)
}

/// The home folder the app works in and the place for its own files. The demo and tests have their own.
nonisolated struct Workspace: Sendable {
    var home: String
    /// The app's own files: the history and the last result.
    var folder: URL
    var trashFolders: [String]
    var isDryRun: Bool
    var preferences: PreferencesStore
    var isDemo = false
    /// Another program instead of the installed Docker.
    var docker: String?
    /// For the demo and tests: confirms items that no scanner knows, and can wait to make the progress visible.
    var confirms: @Sendable (Item) async -> Bool? = { _ in nil }

    var database: URL { folder.appending(path: isDryRun ? "history-dry-run.sqlite" : "history.sqlite") }
    /// The last result of a section.
    func saved(_ section: String) -> URL { folder.appending(path: "last-\(section).json") }
    func save(_ result: some Encodable, of section: String) throws {
        try ownFiles.save(JSONEncoder().encode(result), as: saved(section).lastPathComponent)
    }

    var dockerScanner: DockerScanner { DockerScanner(executable: docker) }

    /// - Returns: `false` when there is nothing to start.
    func startDocker() async -> Bool {
        guard !isDemo, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.docker.docker")
        else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return (try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)) != nil
    }

    static func onThisMac(isDryRun: Bool) -> Workspace {
        // Without a real home folder everything is protected, so nothing can be removed.
        let home = ResolvedPath.follow(NSHomeDirectory()) ?? NSHomeDirectory()
        return Workspace(
            home: home,
            folder: .applicationSupportDirectory.appending(path: "Dustpan"),
            trashFolders: trashFolders(home: home),
            isDryRun: isDryRun,
            preferences: PreferencesStore()
        )
    }

    static func trashFolders(home: String) -> [String] {
        let cloud = home + "/Library/Mobile Documents"
        return [home + "/.Trash", cloud + "/.Trash", cloud + "/com~apple~CloudDocs/.Trash"]
    }

    var places: ProtectedPlaces {
        let preferences = preferences.current
        return .current(
            home: home,
            allowed: Cache.allCases.map(\.path),
            exclusions: preferences.exclusions,
            includesCloudDrive: preferences.includesCloudDrive
        )
    }

    var settings: ScanSettings {
        let preferences = preferences.current
        return ScanSettings(
            home: home,
            projectFolders: preferences.projectFolders ?? [],
            thresholds: preferences.thresholds,
            places: places
        )
    }

    private var files: FilesScanner {
        isDemo ? .trustingChangeDates(settings, minimumSize: 1_000_000) : FilesScanner(settings)
    }

    /// Files suggests an installer because its app is there.
    func appsChanged(since date: Date) -> Bool { files.appsChanged(since: date) }

    private var apps: AppsScanner {
        isDemo ? .trustingChangeDates(settings) : AppsScanner(settings, isDryRun: isDryRun)
    }

    var sorter: FileSorter {
        let isUkrainian = Bundle.main.preferredLocalizations.first == "uk"
        return FileSorter(settings, rules: preferences.current.sortRules, isUkrainian: isUkrainian)
    }

    var spaceScanner: SpaceScanner { SpaceScanner(settings) }

    func scan(_ section: CleaningModel.Section) -> AsyncStream<ScanEvent> {
        switch section {
        case .development: DevelopmentScanner(settings).scan()
        case .files: files.scan()
        case .apps: apps.scan()
        }
    }

    /// Every item goes back to the scanner that found it.
    func isStillValid(_ item: Item) async -> Bool {
        switch item.reason {
        case .notOpened, .added, .unchanged, .installer, .duplicate: await files.isStillValid(item)
        case .notLaunched, .launchUnknown, .leftover: await apps.isStillValid(item)
        case .projectInactive, .worktreeInactive, .cache, .ignoredInWorktree, .unusedInDocker, .sorted:
            await DevelopmentScanner(settings).isStillValid(item)
        }
    }

    var ownFiles: OwnFiles { OwnFiles(folder: folder.path) }

    func makeExecutor() throws -> Executor {
        try ownFiles.prepare()
        let configuration = Executor.Configuration(
            home: home,
            trashFolders: trashFolders,
            database: database.path,
            isDryRun: isDryRun,
            places: { places },
            // The settings may have changed since the scan, so the rules are taken now.
            isStillValid: { item in
                if let answer = await confirms(item) { return answer }
                return await isStillValid(item)
            }
        )
        #if DEBUG
            if isDemo, let docker { return try DemoHome.executor(configuration, docker: docker) }
        #endif
        return try Executor(configuration)
    }
}
