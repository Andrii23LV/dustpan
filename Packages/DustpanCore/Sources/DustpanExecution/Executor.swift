import DustpanModel
import DustpanSystem
import Foundation

public struct OperationProgress: Hashable, Sendable {
    public var completed: Int
    public var total: Int
    /// The item being processed now, `nil` at the end.
    public var current: String?

    public init(completed: Int, total: Int, current: String?) {
        self.completed = completed
        self.total = total
        self.current = current
    }
}

public struct OperationResult<Subject: Sendable>: Sendable {
    public struct Line: Sendable {
        public var subject: Subject
        public var outcome: Outcome
        /// The original folder was gone and was created again (FR-507).
        public var recreatedFolder = false
    }

    public internal(set) var lines: [Line] = []
    /// Not started: the user stopped the operation or the history became unavailable.
    public internal(set) var notStarted: [Subject] = []
    public internal(set) var journalError: JournalError?

    public init() {}

    public var doneCount: Int { lines.count { $0.outcome == .done } }
    /// What is left for "Try Again" (ERR-001).
    public var unfinished: [Subject] {
        lines.filter { $0.outcome != .done && $0.outcome != .shown }.map(\.subject) + notStarted
    }
}

/// The only place that changes the user's files. Works on one item at a time.
public actor Executor {
    public struct Configuration: Sendable {
        public var home: String
        /// Every Trash of this home folder: items from iCloud have their own.
        public var trashFolders: [String]
        public var database: String
        public var isDryRun: Bool
        public var places: ProtectedPlaces
        /// Checks the reason again right before the action, with the same rule the scanner used (SAFE-004).
        public var isStillValid: @Sendable (Item) async -> Bool

        public init(
            home: String,
            trashFolders: [String],
            database: String,
            isDryRun: Bool,
            places: ProtectedPlaces,
            isStillValid: @escaping @Sendable (Item) async -> Bool
        ) {
            self.home = home
            self.trashFolders = trashFolders
            self.database = database
            self.isDryRun = isDryRun
            self.places = places
            self.isStillValid = isStillValid
        }
    }

    public struct Busy: Error {}

    private let configuration: Configuration
    private let mutator: any Mutator
    let journal: Journal
    private let locator: FileLocator
    private let volumeID: Int32
    private var isBusy = false

    /// Opens the history and settles what a crash left unfinished (SAFE-003).
    public init(_ configuration: Configuration) throws {
        try self.init(configuration, mutator: configuration.isDryRun ? DryRunMutator() : LiveMutator())
    }

    init(_ configuration: Configuration, mutator: any Mutator) throws {
        self.configuration = configuration
        self.mutator = mutator
        locator = try FileLocator(volumeOf: configuration.home)
        volumeID = try FileStatus(path: configuration.home).identity.volumeID
        journal = try Journal(path: configuration.database)
        try Self.recover(journal, locator: locator, trashFolders: configuration.trashFolders)
    }

    // MARK: Trash

    public func trash(
        _ items: [Item],
        progress: @Sendable (OperationProgress) async -> Void = { _ in }
    ) async throws -> OperationResult<Item> {
        try await perform(items, kind: .trash, undoOf: nil, name: \.name, progress: progress) { item, operation in
            var item = item
            // Resolved again: a parent folder may have become a symlink since the scan. The journal gets the real path.
            let path = ResolvedPath.resolve(item.path)
            item.path = path ?? item.path
            let status = try? FileStatus(path: item.path)
            // Every folder has several links of its own; only files can have other names.
            let linkCount = status.map { $0.isFolder ? 1 : $0.linkCount } ?? 1
            let entry = try journal.addIntent(
                item,
                linkCount: linkCount,
                operation: operation,
                volumeUUID: locator.volumeUUID,
                at: .now
            )
            let move = path == nil ? Move(.skipped(.missing)) : await moveToTrash(item)
            return (
                OperationResult.Line(subject: item, outcome: move.outcome),
                { [journal] in
                    try journal.update(
                        entry,
                        state: move.state,
                        resultPath: move.path,
                        fileID: move.fileID,
                        problem: move.outcome.problem,
                        at: .now
                    )
                }
            )
        }
    }

    private struct Move {
        var outcome: Outcome
        /// Set when something is in the Trash now.
        var path: String?
        var fileID: UInt64?

        /// Whatever is in the Trash can be put back, even when it is not what was intended.
        /// Without its ID it cannot be recognized later, so the result is honestly unknown.
        var state: EntryState {
            guard path != nil, outcome != .done else { return outcome.state }
            return fileID == nil ? .unknown : .done
        }

        init(_ outcome: Outcome, path: String? = nil, fileID: UInt64? = nil) {
            self.outcome = outcome
            self.path = path
            self.fileID = fileID
        }
    }

    /// `item.path` is already resolved.
    private func moveToTrash(_ item: Item) async -> Move {
        let path = item.path
        guard !configuration.places.contains(path) else { return Move(.skipped(.protectedPlace)) }
        guard !SecretFile.matches((path as NSString).lastPathComponent) else { return Move(.skipped(.secretFile)) }
        do {
            // What the disk says, not the scanner. Cloud-only folders are left alone: listing would download them.
            let status = try FileStatus(path: path)
            guard !status.isCloudOnly else { return Move(.skipped(.cloudOnly)) }
            if status.isFolder {
                let hasLibrary = try FolderEntry.contains(in: path) { ProtectedPlaces.isMediaLibrary($0.name) }
                guard !hasLibrary else { return Move(.skipped(.protectedPlace)) }
            }
        } catch {
            return Move(.skipped(Problem(error)))
        }
        guard await configuration.isStillValid(item) else { return Move(.skipped(.reasonExpired)) }

        // Last, so that as little time as possible passes between this check and the move.
        let status: FileStatus
        do { status = try FileStatus(path: path) } catch { return Move(.skipped(Problem(error))) }
        guard status.identity.volumeID == volumeID else { return Move(.skipped(.protectedPlace)) }
        guard !status.isCloudOnly else { return Move(.skipped(.cloudOnly)) }
        guard status.identity == item.identity else { return Move(.skipped(.changed)) }

        let moved: String?
        do { moved = try mutator.trash(path) } catch { return Move(.failed(Problem(error))) }
        guard let moved else { return Move(.shown) }

        // Something may have replaced the object between the check and the move. Then it goes straight back.
        let movedID = (try? FileStatus(path: moved))?.identity.fileID
        guard movedID == item.identity.fileID else {
            do {
                try mutator.move(moved, to: path)
                return Move(.skipped(.changed))
            } catch {
                return Move(.failed(.changed), path: moved, fileID: movedID)
            }
        }
        return Move(.done, path: moved)
    }

    // MARK: Restore

    /// Puts objects back from the Trash. Never overwrites anything (SAFE-017).
    /// - Parameter keepingBoth: when the place is taken, use the next free name instead of skipping.
    public func restore(
        _ entries: [HistoryEntry],
        keepingBoth: Bool = false,
        progress: @Sendable (OperationProgress) async -> Void = { _ in }
    ) async throws -> OperationResult<HistoryEntry> {
        // Fresh from the journal: the screen may be out of date.
        let current = Dictionary(
            uniqueKeysWithValues: try journal.operations().filter { $0.kind == .trash }.flatMap(\.entries)
                .map { ($0.id, $0) }
        )
        let entries = entries.compactMap { current[$0.id] }.filter { $0.state == .done }
        guard let undoOf = entries.first?.operationID else { return OperationResult() }

        return try await perform(entries.reversed(), kind: .restore, undoOf: undoOf, name: \.name, progress: progress) {
            entry,
            operation in
            guard let source = trashPath(of: entry) else {
                let intent = try journal.addRestoreIntent(
                    entry,
                    from: entry.resultPath ?? "",
                    to: entry.sourcePath,
                    operation: operation,
                    at: .now
                )
                return (
                    OperationResult.Line(subject: entry, outcome: .skipped(.notInTrash)),
                    { [journal] in
                        try journal.update(intent, state: .skipped, problem: .notInTrash, at: .now)
                    }
                )
            }
            var line = OperationResult.Line(subject: entry, outcome: .failed(.placeTaken))
            var destination = keepingBoth ? FileName.available(entry.sourcePath) : entry.sourcePath
            let intent = try journal.addRestoreIntent(
                entry,
                from: source,
                to: destination,
                operation: operation,
                at: .now
            )
            while true {
                (line.outcome, line.recreatedFolder) = putBack(source, to: destination)
                guard keepingBoth, line.outcome == .skipped(.placeTaken) else { break }
                destination = FileName.available(entry.sourcePath)
                // The new destination is recorded first: recovery relies on it.
                try journal.update(intent, state: .intended, resultPath: destination, at: .now)
            }
            let (outcome, path) = (line.outcome, destination)
            return (
                line,
                { [journal] in
                    if outcome == .done {
                        try journal.finishRestore(intent, original: entry.id, path: path, at: .now)
                    } else {
                        try journal.update(intent, state: outcome.state, problem: outcome.problem, at: .now)
                    }
                }
            )
        }
    }

    private func putBack(_ source: String, to destination: String) -> (Outcome, recreatedFolder: Bool) {
        guard !configuration.isDryRun else { return (.shown, false) }
        let parent = (destination as NSString).deletingLastPathComponent
        // A symlink in the way would send the object somewhere else. The recorded path had none.
        var ancestor = parent
        while ancestor != "/" {
            if (try? FileStatus(path: ancestor))?.isSymlink == true { return (.failed(.changed), false) }
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        let recreated = (try? FileStatus(path: parent)) == nil
        do {
            if recreated { try mutator.createFolder(parent) }
            try mutator.move(source, to: destination)
            return (.done, recreated)
        } catch {
            let problem = Problem(error)
            return (problem == .placeTaken ? .skipped(problem) : .failed(problem), recreated)
        }
    }

    /// Where the object is in the Trash now, even if it was renamed there.
    private func trashPath(of entry: HistoryEntry) -> String? {
        Self.find(entry, locator: locator, trashFolders: configuration.trashFolders).trashPath
    }

    // MARK: History

    /// Newest first. Notices what left the Trash since the last time.
    public func history() throws -> [HistoryOperation] {
        var operations = try journal.operations()
        var isChanged = false
        // During an operation the newest entry may be between two states.
        for entry in operations.filter({ $0.kind == .trash }).flatMap(\.entries) where entry.state == .done && !isBusy {
            switch Self.find(entry, locator: locator, trashFolders: configuration.trashFolders) {
            case .inTrash(let path):
                guard path != entry.resultPath else { continue }
                try journal.update(entry.id, state: .done, resultPath: path, at: .now)
            case .elsewhere:
                // The user took it out of the Trash.
                try journal.update(entry.id, state: .restored, at: .now)
            case .nowhere:
                try journal.update(entry.id, state: .gone, at: .now)
            }
            isChanged = true
        }
        if isChanged { operations = try journal.operations() }
        return operations
    }

    /// Forgets operations before the date. Files stay in the Trash, but the app can no longer put them back.
    public func forgetHistory(before date: Date) throws {
        guard !isBusy else { throw Busy() }
        try journal.removeOperations(before: date)
    }

    // MARK: Shared steps

    private typealias Record = () throws -> Void

    /// Journal first, action second, result third. One failure does not stop the rest (SAFE-011).
    private func perform<Subject: Sendable>(
        _ subjects: [Subject],
        kind: HistoryOperation.Kind,
        undoOf: Int64?,
        name: (Subject) -> String,
        progress: @Sendable (OperationProgress) async -> Void,
        step: (Subject, Int64) async throws -> (OperationResult<Subject>.Line, Record)
    ) async throws -> OperationResult<Subject> {
        guard !isBusy else { throw Busy() }
        guard !subjects.isEmpty else { return OperationResult() }
        isBusy = true
        defer { isBusy = false }

        let operation = try journal.addOperation(kind, undoOf: undoOf, at: .now)
        var result = OperationResult<Subject>()
        for (index, subject) in subjects.enumerated() {
            guard !Task.isCancelled else { break }
            await progress(OperationProgress(completed: index, total: subjects.count, current: name(subject)))
            do {
                let (line, record) = try await step(subject, operation)
                result.lines.append(line)
                try record()
            } catch let error as JournalError {
                result.journalError = error
                break
            }
        }
        result.notStarted = Array(subjects[result.lines.count...])
        if let error = result.journalError, result.lines.isEmpty { throw error }
        await progress(OperationProgress(completed: result.lines.count, total: subjects.count, current: nil))
        return result
    }

    private enum Location {
        case inTrash(String)
        case elsewhere(String)
        case nowhere

        var trashPath: String? { if case .inTrash(let path) = self { path } else { nil } }
    }

    private static func find(_ entry: HistoryEntry, locator: FileLocator, trashFolders: [String]) -> Location {
        guard entry.volumeUUID == locator.volumeUUID else { return .nowhere }
        // The folder macOS really used counts as the Trash too.
        let used = (entry.undoOf == nil ? entry.resultPath : entry.sourcePath).map {
            ($0 as NSString).deletingLastPathComponent
        }
        let trash = trashFolders + [used].compactMap(\.self)
        func isEntry(_ path: String) -> Bool { (try? FileStatus(path: path))?.identity.fileID == entry.fileID }
        func location(_ path: String) -> Location {
            trash.contains { path.hasPrefix($0 + "/") } ? .inTrash(path) : .elsewhere(path)
        }
        for path in [entry.resultPath, entry.sourcePath].compactMap(\.self) where isEntry(path) {
            return location(path)
        }
        guard let path = locator.path(of: entry.fileID) else { return .nowhere }
        let found = location(path)
        // The ID of a hard-linked file may lead to another of its names, which was never in the Trash.
        if case .elsewhere = found, entry.linkCount > 1 { return .nowhere }
        return found
    }

    private static func recover(_ journal: Journal, locator: FileLocator, trashFolders: [String]) throws {
        for operation in try journal.operations() {
            for entry in operation.entries where entry.state == .intended {
                switch (operation.kind, find(entry, locator: locator, trashFolders: trashFolders)) {
                case (.trash, .inTrash(let path)):
                    try journal.update(entry.id, state: .done, resultPath: path, at: .now)
                case (.trash, .elsewhere(entry.sourcePath)), (.restore, .inTrash):
                    try journal.update(entry.id, state: .skipped, problem: .interrupted, at: .now)
                case (.restore, .elsewhere(let path)):
                    guard let original = entry.undoOf else { continue }
                    try journal.finishRestore(entry.id, original: original, path: path, at: .now)
                case (.trash, _), (.restore, .nowhere):
                    try journal.update(entry.id, state: .unknown, at: .now)
                }
            }
        }
    }
}

public enum FileName {
    /// The path itself when it is free, otherwise `report 2.pdf`, `report 3.pdf`, the way Finder does it.
    public static func available(_ path: String) -> String {
        let fileExtension = (path as NSString).pathExtension
        let base = fileExtension.isEmpty ? path : (path as NSString).deletingPathExtension
        var candidate = path
        var number = 2
        while (try? FileStatus(path: candidate)) != nil {
            candidate = "\(base) \(number)" + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
            number += 1
        }
        return candidate
    }
}

extension Outcome {
    var state: EntryState {
        switch self {
        case .done: .done
        case .shown: .shown
        case .skipped: .skipped
        case .failed: .failed
        case .unknown: .unknown
        }
    }

    var problem: Problem? {
        switch self {
        case .skipped(let problem), .failed(let problem): problem
        case .done, .shown, .unknown: nil
        }
    }
}
