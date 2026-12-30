#if DEBUG
    import DustpanExecution
    import DustpanModel
    import DustpanSystem
    import Foundation

    /// `--demo` opens the app with a history made from its own files in a temporary folder.
    /// These files really go to the Trash and back, so undo can be tried by hand. Nothing else is touched.
    enum DemoData {
        static let folder = URL.temporaryDirectory.appending(
            path: "dustpan-demo-\(ProcessInfo.processInfo.processIdentifier)"
        )

        nonisolated static func makeExecutor(folder: URL) throws -> Executor {
            let homeURL = folder.appending(path: "home")
            try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
            guard let home = ResolvedPath.resolve(homeURL.path), let realHome = ResolvedPath.resolve(NSHomeDirectory())
            else { throw POSIXError(.ENOENT) }
            return try Executor(
                .init(
                    home: home,
                    trashFolders: AppMode.trashFolders(home: realHome),
                    database: folder.appending(path: "history.sqlite").path,
                    isDryRun: false,
                    places: ProtectedPlaces(home: home),
                    isStillValid: { _ in true }
                )
            )
        }

        static func fill(_ executor: Executor) async throws {
            let home = folder.appending(path: "home").path
            func item(_ path: String, _ kind: ItemKind, _ size: Int64, _ reason: Reason) throws -> Item {
                let url = URL(filePath: home + "/" + path)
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
                try item("Work/\($0)/node_modules", .nodeModules, 780_000_000, .projectInactive(days: 64))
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
#endif
