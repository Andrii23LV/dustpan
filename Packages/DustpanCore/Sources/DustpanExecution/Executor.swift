import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation

public struct OperationProgress: Hashable, Sendable {
    public var completed: Int
    public var total: Int
    /// The item being processed now, `nil` at the end.
    public var current: String?
    /// How the item before the current one ended.
    public var last: Outcome?

    public init(completed: Int, total: Int, current: String?, last: Outcome? = nil) {
        self.completed = completed
        self.total = total
        self.current = current
        self.last = last
    }
}

public struct OperationResult<Subject: Sendable>: Sendable {
    public struct Line: Sendable {
        public var subject: Subject
        public var outcome: Outcome
        /// The original folder was gone and was created again (FR-507).
        public var recreatedFolder = false
        /// The branch has moved or is open elsewhere, so the worktree is back without it (FR-109).
        public var isDetached = false
        /// Git could not delete every file of the worktree.
        public var hasLeftovers = false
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
        /// Asked before every item: the user may add an exclusion while the app runs.
        public var places: @Sendable () -> ProtectedPlaces
        /// Checks the reason again right before the action, with the same rule the scanner used (SAFE-004).
        public var isStillValid: @Sendable (Item) async -> Bool

        public init(
            home: String,
            trashFolders: [String],
            database: String,
            isDryRun: Bool,
            places: @escaping @Sendable () -> ProtectedPlaces,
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
    let mutator: any Mutator
    private let git: Git?
    let docker: Docker?
    let journal: Journal
    private let locator: FileLocator
    private let volumeID: Int32
    private var isBusy = false

    /// Opens the history and settles what a crash left unfinished (SAFE-003).
    public init(_ configuration: Configuration) throws {
        try self.init(configuration, mutator: configuration.isDryRun ? DryRunMutator() : LiveMutator())
    }

    init(_ configuration: Configuration, mutator: any Mutator, git: Git? = .installed, docker: Docker? = .installed)
        throws
    {
        self.configuration = configuration
        self.mutator = mutator
        self.git = git?.uncancellable
        self.docker = docker?.uncancellable
        locator = try FileLocator(volumeOf: configuration.home)
        volumeID = try FileStatus(path: configuration.home).identity.volumeID
        journal = try Journal(path: configuration.database)
        try Self.recoverDocker(journal, self.docker)
        try Self.recover(journal, locator: locator, trashFolders: configuration.trashFolders, git: self.git)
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
            if item.kind == .worktree { return try await removeWorktree(item, operation: operation) }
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
        guard !configuration.places().contains(path) else { return Move(.skipped(.protectedPlace)) }
        guard !SecretFile.matches((path as NSString).lastPathComponent) else { return Move(.skipped(.secretFile)) }
        do {
            // What the disk says, not the scanner. Cloud-only folders are left alone: listing would download them.
            let status = try FileStatus(path: path)
            guard !status.isCloudOnly else { return Move(.skipped(.cloudOnly)) }
            if status.isFolder {
                // Caches of package managers hold clones of their own.
                let mayHoldRepositories = item.kind == .cache
                var hasRepository = false
                guard !isInsidePackage(path) else { return Move(.skipped(.protectedPlace)) }
                let hasLibrary = try FolderEntry.contains(in: path) {
                    if $0.name == ".git" { hasRepository = true }
                    return ProtectedPlaces.isMediaLibrary($0.name)
                }
                guard !hasLibrary else { return Move(.skipped(.protectedPlace)) }
                guard mayHoldRepositories || !hasRepository else { return Move(.skipped(.containsRepository)) }
            }
        } catch {
            return Move(.skipped(Problem(error)))
        }
        guard await isStillValid(item) else { return Move(.skipped(.reasonExpired)) }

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
                // Where the path leads now is where it came from.
                try mutator.move(moved, to: ResolvedPath.resolve(path) ?? path)
                return Move(.skipped(.changed))
            } catch {
                return Move(.failed(.changed), path: moved, fileID: movedID)
            }
        }
        return Move(.done, path: moved)
    }

    /// An app or a library is one item: nothing is taken out of it (SAFE-008).
    private func isInsidePackage(_ path: String) -> Bool {
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > configuration.home.count {
            if FolderEntry.isPackage(folder) { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    /// In a task of its own: "Stop" must not turn the current item into a skipped one.
    private func isStillValid(_ item: Item) async -> Bool {
        let check = configuration.isStillValid
        return await Task.detached { await check(item) }.value
    }

    // MARK: Sorting

    /// Moves files into folders. Never overwrites anything, and History puts them back (FR-327, FR-329).
    public func sort(
        _ moves: [SortMove],
        progress: @Sendable (OperationProgress) async -> Void = { _ in }
    ) async throws -> OperationResult<SortMove> {
        try await perform(moves, kind: .sort, undoOf: nil, name: \.item.name, progress: progress) { move, operation in
            var item = move.item
            item.path = ResolvedPath.resolve(item.path) ?? item.path
            let folder = FileSorter.accepts(move.folder, home: configuration.home, places: configuration.places())
            let place = (folder ?? move.folder) + "/" + item.name
            var destination = FileName.available(place)
            let entry = try journal.addIntent(
                item,
                linkCount: (try? FileStatus(path: item.path))?.linkCount ?? 1,
                resultPath: destination,
                operation: operation,
                volumeUUID: locator.volumeUUID,
                at: .now
            )
            var result = Move(.skipped(.protectedPlace))
            // Only files right in Downloads (FR-320).
            while folder != nil, isInDownloads(item.path) {
                result = moveIntoFolder(item, to: destination)
                guard result.outcome == .failed(.placeTaken) else { break }
                // Taken a moment ago. The new destination is recorded first: recovery relies on it.
                destination = FileName.available(place)
                try journal.update(entry, state: .intended, resultPath: destination, at: .now)
            }
            return (
                OperationResult.Line(subject: move, outcome: result.outcome),
                { [journal, result] in
                    try journal.update(
                        entry,
                        state: result.state,
                        fileID: result.fileID,
                        problem: result.outcome.problem,
                        at: .now
                    )
                }
            )
        }
    }

    private func isInDownloads(_ path: String) -> Bool {
        (path as NSString).deletingLastPathComponent == FileSorter.downloads(of: configuration.home)
    }

    private func moveIntoFolder(_ item: Item, to destination: String) -> Move {
        guard !configuration.places().contains(item.path) else { return Move(.skipped(.protectedPlace)) }
        let status: FileStatus
        do { status = try FileStatus(path: item.path) } catch { return Move(.skipped(Problem(error))) }
        guard status.identity.volumeID == volumeID else { return Move(.skipped(.protectedPlace)) }
        guard status.identity == item.identity else { return Move(.skipped(.changed)) }
        guard FileSorter.isReady(item.path, RunningProcesses()) else { return Move(.skipped(.reasonExpired)) }
        guard !configuration.isDryRun else { return Move(.shown) }
        do {
            try mutator.createFolder((destination as NSString).deletingLastPathComponent)
            try mutator.move(item.path, to: destination)
        } catch {
            return Move(.failed(Problem(error)))
        }
        // Something may have replaced the file between the check and the move. Then it goes straight back.
        let movedID = (try? FileStatus(path: destination))?.identity.fileID
        guard movedID == item.identity.fileID else {
            guard (try? mutator.move(destination, to: item.path)) == nil else { return Move(.skipped(.changed)) }
            return Move(.failed(.changed), path: destination, fileID: movedID)
        }
        return Move(.done, path: destination)
    }

    // MARK: Worktrees

    /// Ignored files that do not come back go to the Trash, then git removes the worktree (FR-107).
    private func removeWorktree(_ item: Item, operation: Int64) async throws -> (
        OperationResult<Item>.Line, Record
    ) {
        let path = item.path
        let all = (try? git?.worktrees(of: path)) ?? []
        let record = all.dropFirst().first { $0.path == path }
        let intent = try journal.addIntent(
            item,
            linkCount: 1,
            worktree: record.map {
                WorktreeRecord(repository: all[0].path, branch: $0.branch, commit: $0.commit)
            },
            operation: operation,
            volumeUUID: locator.volumeUUID,
            at: .now
        )
        func result(_ outcome: Outcome) -> (OperationResult<Item>.Line, Record) {
            (
                OperationResult.Line(subject: item, outcome: outcome),
                { [journal] in
                    try journal.update(intent, state: outcome.state, problem: outcome.problem, at: .now)
                }
            )
        }
        guard !configuration.places().contains(path) else { return result(.skipped(.protectedPlace)) }
        guard let git, record != nil else { return result(.skipped(.reasonExpired)) }
        guard await isStillValid(item) else { return result(.skipped(.reasonExpired)) }
        let ignored: [String]
        do {
            let status = try FileStatus(path: path)
            guard status.identity.volumeID == volumeID else { return result(.skipped(.protectedPlace)) }
            // Not the date: it changes when node_modules inside are cleaned. Git and the rules look at the content.
            guard status.identity.fileID == item.identity.fileID else { return result(.skipped(.changed)) }
            ignored = Finding.Worktree.filesToKeep(try git.status(of: path).ignored)
        } catch {
            return result(.skipped(Problem(error)))
        }

        var moved: [(entry: Int64, from: String, to: String)] = []
        /// Everything stays as it was, or stays restorable when even that fails.
        /// All files first, records after them: the history may be what is broken.
        func putFilesBack(_ problem: Problem) throws {
            let back = moved.reversed().filter { (try? mutator.move($0.to, to: $0.from)) != nil }
            for file in back { try journal.update(file.entry, state: .skipped, problem: problem, at: .now) }
        }
        do {
            for name in ignored {
                let problem = try await trashIgnored(path + "/" + name, operation: operation) { moved.append($0) }
                guard let problem else { continue }
                try putFilesBack(problem)
                return result(.failed(problem))
            }
        } catch {
            try? putFilesBack(.interrupted)
            throw error
        }
        // Moving took time, and git deletes new ignored files without a word.
        if !configuration.isDryRun {
            let status = try? git.status(of: path)
            guard let status, status.changed == 0, Finding.Worktree.filesToKeep(status.ignored).isEmpty else {
                try putFilesBack(.changed)
                return result(.skipped(.changed))
            }
        }
        do {
            return result(try mutator.removeWorktree(path, of: all[0].path, git: git) ? .done : .shown)
        } catch {
            let problem = Problem(error)
            let isListed = (try? git.worktrees(of: all[0].path))?.contains { $0.path == path }
            // Git has let the worktree go but could not delete every file. It can be made again.
            if isListed == false {
                let hasLeftovers = (try? FileStatus(path: path)) != nil
                return (
                    OperationResult.Line(subject: item, outcome: .done, hasLeftovers: hasLeftovers),
                    { [journal] in
                        try journal.update(intent, state: .done, problem: hasLeftovers ? .leftovers : nil, at: .now)
                    }
                )
            }
            try putFilesBack(problem)
            // Git refused, or it was stopped halfway.
            let isWhole = isListed == true && (try? git.status(of: path).changed) == 0
            return result(isWhole ? .failed(problem) : .unknown)
        }
    }

    /// Secrets are fine here: they go to the Trash and nowhere else (SAFE-018).
    /// - Returns: why it stayed.
    private func trashIgnored(
        _ path: String,
        operation: Int64,
        moved: ((entry: Int64, from: String, to: String)) -> Void
    ) async throws -> Problem? {
        // It could not be put back from there.
        guard !configuration.places().forRestore.contains(path) else { return .protectedPlace }
        let item: Item
        let linkCount: Int
        do {
            let status = try FileStatus(path: path)
            let usage = try await Task.detached { try await DiskUsage.measure(path) }.value
            linkCount = status.isFolder ? 1 : status.linkCount
            item = Item(
                kind: status.isFolder ? .folder : .file,
                path: path,
                size: usage.size,
                guaranteedSize: usage.guaranteedSize,
                identity: status.identity,
                reason: .ignoredInWorktree
            )
        } catch {
            return Problem(error)
        }
        let entry = try journal.addIntent(
            item,
            linkCount: linkCount,
            operation: operation,
            volumeUUID: locator.volumeUUID,
            at: .now
        )
        do {
            guard let result = try mutator.trash(path) else {
                try journal.update(entry, state: .shown, at: .now)
                return nil
            }
            moved((entry, path, result))
            let fileID = (try? FileStatus(path: result))?.identity.fileID
            try journal.update(
                entry,
                state: fileID == nil ? .unknown : .done,
                resultPath: result,
                fileID: fileID,
                at: .now
            )
            return nil
        } catch let error as JournalError {
            throw error
        } catch {
            try journal.update(entry, state: .failed, problem: Problem(error), at: .now)
            return Problem(error)
        }
    }

    private func canBeMadeAgain(_ record: WorktreeRecord) -> Problem? {
        guard let git, record.repository.hasPrefix("/"),
            (try? FileStatus(path: record.repository))?.isFolder == true
        else { return .repositoryMissing }
        return (try? git.hasCommit(record.commit, in: record.repository)) == true ? nil : .commitMissing
    }

    /// Not when it can never come back, and not when the user has made it again.
    private func mustComeFirst(_ worktree: HistoryEntry) -> Bool {
        guard let record = worktree.worktree, canBeMadeAgain(record) == nil else { return false }
        return (try? git?.worktrees(of: record.repository))?.contains { $0.path == worktree.sourcePath } != true
    }

    /// The branch when it still points at the same commit and is free, otherwise the commit itself (FR-109).
    private func restoreWorktree(_ entry: HistoryEntry, to path: String, operation: Int64) throws -> (
        OperationResult<HistoryEntry>.Line, Record
    ) {
        let intent = try journal.addRestoreIntent(
            entry,
            from: entry.worktree?.repository ?? "",
            to: path,
            operation: operation,
            at: .now
        )
        var line = OperationResult.Line(subject: entry, outcome: Outcome.done)
        do {
            guard !configuration.places().forRestore.contains(path) else { throw Problem.protectedPlace }
            guard let record = entry.worktree, let git else { throw Problem.repositoryMissing }
            if let problem = canBeMadeAgain(record) { throw problem }
            guard (try? FileStatus(path: path)) == nil else { throw Problem.placeTaken }
            guard !hasSymlink(above: path) else { throw Problem.changed }
            var isFree = false
            if let branch = record.branch, try git.commit(ofBranch: branch, in: record.repository) == record.commit {
                isFree = try !git.worktrees(of: record.repository).contains { $0.branch == branch }
            }
            func add(_ target: String, isDetached: Bool) throws {
                try mutator.addWorktree(path, of: record.repository, target: target, isDetached: isDetached, git: git)
            }
            do {
                guard isFree, let branch = record.branch else { throw Problem.placeTaken }
                try add(branch, isDetached: false)
            } catch {
                // Git may know better: a branch that is being rebased elsewhere is not in the list.
                guard (try? FileStatus(path: path)) == nil else { throw error }
                try add(record.commit, isDetached: true)
                line.isDetached = record.branch != nil
            }
            if configuration.isDryRun { line.outcome = .shown }
        } catch {
            let problem = Problem(error)
            line.outcome = [.placeTaken, .protectedPlace].contains(problem) ? .skipped(problem) : .failed(problem)
        }
        return (
            line,
            { [journal, line] in
                if line.outcome == .done {
                    try journal.finishRestore(intent, original: entry.id, path: path, at: .now)
                } else {
                    try journal.update(intent, state: line.outcome.state, problem: line.outcome.problem, at: .now)
                }
            }
        )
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
            uniqueKeysWithValues: try journal.operations().filter(\.kind.isReversible).flatMap(\.entries)
                .map { ($0.id, $0) }
        )
        let entries = entries.compactMap { current[$0.id] }.filter { $0.state == .done }
        guard let undoOf = entries.first?.operationID else { return OperationResult() }
        // Last moved, first back; worktrees before the files that belong inside them.
        let ordered =
            entries.reversed().filter { $0.kind == .worktree }
            + entries.reversed().filter { $0.kind != .worktree }
        /// Where they are now.
        var restoredWorktrees: [Int64: String] = [:]

        return try await perform(ordered, kind: .restore, undoOf: undoOf, name: \.name, progress: progress) {
            entry,
            operation in
            if entry.kind == .worktree {
                let path = keepingBoth ? FileName.available(entry.sourcePath) : entry.sourcePath
                let result = try restoreWorktree(entry, to: path, operation: operation)
                if result.0.outcome == .done { restoredWorktrees[entry.id] = path }
                return result
            }
            // Alone, the file would take the place of its worktree.
            let worktree = current.values.first {
                $0.kind == .worktree && $0.state == .done && $0.operationID == entry.operationID
                    && entry.sourcePath.hasPrefix($0.sourcePath + "/")
            }
            let newPlace = worktree.flatMap { restoredWorktrees[$0.id] }
            let mustWait = newPlace == nil && worktree.map(mustComeFirst) == true
            /// Next to its worktree, wherever that is now.
            let place =
                if let worktree, let newPlace { newPlace + entry.sourcePath.dropFirst(worktree.sourcePath.count) } else
                {
                    entry.sourcePath
                }
            let source = mustWait ? nil : trashPath(of: entry)
            guard let source else {
                let problem = mustWait ? Problem.worktreeNotRestored : .notInTrash
                let intent = try journal.addRestoreIntent(
                    entry,
                    from: entry.resultPath ?? "",
                    to: entry.sourcePath,
                    operation: operation,
                    at: .now
                )
                return (
                    OperationResult.Line(subject: entry, outcome: .skipped(problem)),
                    { [journal] in
                        try journal.update(intent, state: .skipped, problem: problem, at: .now)
                    }
                )
            }
            var line = OperationResult.Line(subject: entry, outcome: .failed(.placeTaken))
            var destination = keepingBoth ? FileName.available(place) : place
            let fileID = (try? FileStatus(path: source))?.identity.fileID
            let intent = try journal.addRestoreIntent(
                entry,
                from: source,
                to: destination,
                fileID: fileID,
                operation: operation,
                at: .now
            )
            while true {
                guard mayMove(entry, from: source, to: destination) else {
                    line.outcome = .skipped(.protectedPlace)
                    break
                }
                (line.outcome, line.recreatedFolder) = putBack(source, fileID, to: destination)
                guard keepingBoth, line.outcome == .skipped(.placeTaken) else { break }
                destination = FileName.available(place)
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

    /// The history is a file, and another program may have changed it. So its paths get the same check
    /// as those of a scanner (SAFE-020).
    private func mayMove(_ entry: HistoryEntry, from source: String, to destination: String) -> Bool {
        let places = configuration.places().forRestore
        // Sorted files come from Downloads. They are not in the Trash but among the files of the user.
        if case .sorted = entry.reason,
            places.contains(source) || FileSorter.isSecret(source) || !isInDownloads(destination)
        {
            return false
        }
        return !places.contains(destination)
    }

    private func putBack(_ source: String, _ fileID: UInt64?, to destination: String) -> (
        Outcome, recreatedFolder: Bool
    ) {
        guard !configuration.isDryRun else { return (.shown, false) }
        let parent = (destination as NSString).deletingLastPathComponent
        guard !hasSymlink(above: destination) else { return (.failed(.changed), false) }
        let recreated = (try? FileStatus(path: parent)) == nil
        do {
            if recreated { try mutator.createFolder(parent) }
            try mutator.move(source, to: destination)
            // Something may have replaced the object since it was found. Then it goes straight back.
            guard (try? FileStatus(path: destination))?.identity.fileID == fileID else {
                let isBack = (try? mutator.move(destination, to: source)) != nil
                return (isBack ? .skipped(.changed) : .failed(.changed), recreated)
            }
            return (.done, recreated)
        } catch {
            let problem = Problem(error)
            return (problem == .placeTaken ? .skipped(problem) : .failed(problem), recreated)
        }
    }

    /// A symlink in the way would send the object somewhere else. The recorded path had none.
    private func hasSymlink(above path: String) -> Bool {
        var ancestor = (path as NSString).deletingLastPathComponent
        while ancestor.count > 1 {
            if (try? FileStatus(path: ancestor))?.isSymlink == true { return true }
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        return false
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
        for entry in operations.filter(\.kind.isReversible).flatMap(\.entries)
        where entry.state == .done && entry.kind != .worktree && !isBusy {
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
        // On a full disk this fails, but the history must go on working. The next launch tries again.
        try? journal.dropTraces()
    }

    /// Also the saved results of the scans: they have names of files too (FR-509).
    public func eraseHistory() throws {
        guard !isBusy else { throw Busy() }
        try OwnFiles(folder: (configuration.database as NSString).deletingLastPathComponent).eraseResults()
        try forgetHistory(before: .distantFuture)
    }

    // MARK: Shared steps

    typealias Record = () throws -> Void

    /// Journal first, action second, result third. One failure does not stop the rest (SAFE-011).
    func perform<Subject: Sendable>(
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
            await progress(
                OperationProgress(
                    completed: index,
                    total: subjects.count,
                    current: name(subject),
                    last: result.lines.last?.outcome
                )
            )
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
        await progress(
            OperationProgress(
                completed: result.lines.count,
                total: subjects.count,
                current: nil,
                last: result.lines.last?.outcome
            )
        )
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
        let isSorted = if case .sorted = entry.reason { true } else { false }
        // The folder macOS really used counts as the Trash too. The history may have been changed (SAFE-020),
        // so it has to be one; only sorted files are in a folder of the user.
        func isTrash(_ folder: String) -> Bool {
            let folder = folder as NSString
            // The second one is on other disks, with the number of the user inside.
            return folder.lastPathComponent == ".Trash"
                || (folder.deletingLastPathComponent as NSString).lastPathComponent == ".Trashes"
        }
        let used = (entry.undoOf == nil ? entry.resultPath : entry.sourcePath)
            .map { ($0 as NSString).deletingLastPathComponent }
            .flatMap { isSorted || isTrash($0) ? $0 : nil }
        let trash = trashFolders + [used].compactMap(\.self)
        func isEntry(_ path: String) -> Bool { (try? FileStatus(path: path))?.identity.fileID == entry.fileID }
        /// A rule may sort into a folder that Downloads is in, so this comes first.
        let home = entry.undoOf == nil ? entry.sourcePath : entry.resultPath
        func location(_ path: String) -> Location {
            path != home && trash.contains { path.hasPrefix($0 + "/") } && !path.split(separator: "/").contains("..")
                ? .inTrash(path) : .elsewhere(path)
        }
        for path in [entry.resultPath, entry.sourcePath].compactMap(\.self) where isEntry(path) {
            return location(path)
        }
        guard let path = locator.path(of: entry.fileID) else {
            // People go on working with sorted files, and apps save a document as a new file with the old creation date.
            // A file made after the sorting is another one.
            if case .sorted = entry.reason, entry.state == .done, let path = entry.resultPath,
                (try? FileStatus(path: path))?.isFolder == false,
                let created = try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date,
                created <= entry.updatedAt
            {
                return .inTrash(path)
            }
            return .nowhere
        }
        let found = location(path)
        // The ID of a hard-linked file may lead to another of its names, which was never in the Trash.
        if case .elsewhere = found, entry.linkCount > 1 { return .nowhere }
        return found
    }

    private static func recover(_ journal: Journal, locator: FileLocator, trashFolders: [String], git: Git?) throws {
        for operation in try journal.operations() {
            for entry in operation.entries where entry.state == .intended && entry.docker == nil {
                if entry.kind == .worktree {
                    try recoverWorktree(entry, journal, git)
                    continue
                }
                switch (operation.kind, find(entry, locator: locator, trashFolders: trashFolders)) {
                // A sorted file is in the folder it was meant for, which counts as its "Trash".
                case (.trash, .inTrash(let path)), (.sort, .inTrash(let path)):
                    try journal.update(entry.id, state: .done, resultPath: path, at: .now)
                case (.trash, .elsewhere(entry.sourcePath)), (.sort, .elsewhere(entry.sourcePath)),
                    (.restore, .inTrash):
                    try journal.update(entry.id, state: .skipped, problem: .interrupted, at: .now)
                case (.restore, .elsewhere(let path)):
                    guard let original = entry.undoOf else { continue }
                    try journal.finishRestore(entry.id, original: original, path: path, at: .now)
                case (.trash, _), (.sort, _), (.restore, .nowhere), (.delete, _):
                    try journal.update(entry.id, state: .unknown, at: .now)
                }
            }
        }
    }

    private static func recoverWorktree(_ entry: HistoryEntry, _ journal: Journal, _ git: Git?) throws {
        let path = entry.originalPath
        // A half-deleted or half-made worktree shows up as changed files.
        let exists = (try? FileStatus(path: path)) != nil
        let isWhole = exists && (try? git?.status(of: path).changed) == 0
        switch (entry.undoOf, exists) {
        case (nil, false): try journal.update(entry.id, state: .done, at: .now)
        case (let original?, true) where isWhole:
            try journal.finishRestore(entry.id, original: original, path: path, at: .now)
        case (nil, true) where isWhole, (_?, false):
            try journal.update(entry.id, state: .skipped, problem: .interrupted, at: .now)
        default: try journal.update(entry.id, state: .unknown, at: .now)
        }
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
