import DustpanExecution
import DustpanModel
import DustpanSystem
import Foundation

enum AppMode {
    /// A debug build only shows what it would do, unless it was started with `--live` (SAFE-014).
    static func isDryRun(isDebug: Bool, arguments: [String]) -> Bool {
        isDebug && !arguments.contains("--live")
    }

    #if DEBUG
        static let isDebug = true
    #else
        static let isDebug = false
    #endif

    static let isDryRun = isDryRun(isDebug: isDebug, arguments: ProcessInfo.processInfo.arguments)

    #if DEBUG
        static let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")
    #else
        static let isDemo = false
    #endif

    static var databaseURL: URL {
        URL.applicationSupportDirectory.appending(path: "Dustpan/\(isDryRun ? "history-dry-run" : "history").sqlite")
    }

    nonisolated static func trashFolders(home: String) -> [String] {
        let cloud = home + "/Library/Mobile Documents"
        return [home + "/.Trash", cloud + "/.Trash", cloud + "/com~apple~CloudDocs/.Trash"]
    }

    nonisolated static func makeExecutor(database: URL, isDryRun: Bool) throws -> Executor {
        try FileManager.default.createDirectory(
            at: database.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard let home = ResolvedPath.resolve(NSHomeDirectory()) else { throw POSIXError(.ENOENT) }
        return try Executor(
            .init(
                home: home,
                trashFolders: trashFolders(home: home),
                database: database.path,
                isDryRun: isDryRun,
                places: .current(home: home),
                // No scanner yet, so there is nothing to confirm a reason with.
                isStillValid: { _ in false }
            )
        )
    }
}
