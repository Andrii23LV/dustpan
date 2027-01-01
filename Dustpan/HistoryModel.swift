import DustpanExecution
import DustpanModel
import Foundation
import Observation

@Observable
final class HistoryModel: PreviewList {
    struct Day: Identifiable {
        let id: Date
        var operations: [HistoryOperation]
    }

    /// Items that could not go back because something else is at their place (FR-506).
    struct Conflict: Identifiable {
        let id = UUID()
        var entries: [HistoryEntry]
        /// Files of a worktree that wait for it.
        var waiting: [HistoryEntry]
        var restored: Int
        var total: Int
    }

    private(set) var operations: [HistoryOperation] = []
    /// Cleaning is off while the history does not work (ERR-007).
    private(set) var isUnavailable = false
    var isWorking = false { didSet { if isWorking { willWork() } } }
    /// Every change on the disk passes here. Stops the map of the space (SPC-006).
    @ObservationIgnored var willWork: () -> Void = {}
    private(set) var recreatedFolders = false
    /// A worktree came back without its branch (FR-109).
    private(set) var detachedWorktrees = false
    var conflict: Conflict?
    var search = ""
    /// Grows with every Edit › Find.
    var findRequests = 0
    var kind: ItemKind?
    /// The operations whose files are on the screen.
    var expanded: Set<HistoryOperation.ID> = []
    var focused: HistoryEntry.ID?
    var isPreviewing = false
    var previewRequests = 0

    let database: URL
    private let makeExecutor: @Sendable () throws -> Executor
    /// One opening shared by all callers: the history can be open only once.
    private var opening: Task<Executor, any Error>?

    /// The operation that Undo puts back now.
    @ObservationIgnored private var registeredUndo: HistoryOperation.ID?

    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet {
            registeredUndo = nil
            registerUndo()
        }
    }

    init(database: URL, makeExecutor: @escaping @Sendable () throws -> Executor) {
        self.database = database
        self.makeExecutor = makeExecutor
    }

    var totals: HistoryTotals { HistoryTotals(operations) }

    /// For the overview (FR-513). Not longer than the history is kept; `nil` when nothing was freed.
    func freed(keepingDays: Int, now: Date = .now) -> (days: Int, size: Int64)? {
        let days = (1..<90).contains(keepingDays) ? 30 : 90
        let size = HistoryTotals(operations, since: now - Double(days) * 86_400).freed
        return size > 0 ? (days, size) : nil
    }

    /// Only the newest operation. An older one is never undone in its place (FR-503).
    var lastUndoable: HistoryOperation? {
        guard let last = operations.first, case .canRestore = last.status else { return nil }
        return last
    }

    /// The operation that has just ended, `nil` when the history does not work.
    var newest: HistoryOperation.ID? { isUnavailable ? nil : operations.first?.id }

    /// For "Put All Back" next to a summary: a later action elsewhere must not be undone from there.
    func undoable(_ id: HistoryOperation.ID?) -> HistoryOperation? { lastUndoable?.id == id ? lastUndoable : nil }

    var days: [Day] {
        let found = operations.filter { operation in
            operation.entries.contains { entry in
                (kind == nil || entry.kind == kind)
                    && (search.isEmpty || entry.originalPath.localizedStandardContains(search))
            }
        }
        return Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.startedAt) }
            .map { Day(id: $0, operations: $1) }
            .sorted { $0.id > $1.id }
    }

    /// Only what is still in the Trash: there is nothing to show of the rest (PRV-041).
    var shownRows: [HistoryEntry] {
        days.flatMap(\.operations).filter { expanded.contains($0.id) }.flatMap(\.entries)
            .filter { $0.trashPath != nil }
    }

    var isRemoving: Bool { isWorking }

    /// The names the file and its copies had before the Trash. One of them may say that the content is a secret.
    func names(of entry: HistoryEntry) -> [String] {
        guard case .duplicate(let kept) = entry.reason else { return [entry.name] }
        let entries = operations.first { $0.id == entry.operationID }?.entries ?? []
        return [entry.name, (kept as NSString).lastPathComponent]
            + entries.filter { $0.reason == entry.reason }.map(\.name)
    }

    /// Nothing is chosen in the history.
    func toggle(_ row: HistoryEntry) {}

    /// - Parameter keepingDays: older operations are forgotten; 0 keeps everything.
    func load(keepingDays: Int = 0) async {
        await attempt { executor in
            if keepingDays > 0 {
                try await executor.forgetHistory(before: .now - Double(keepingDays) * 86_400)
            }
        }
    }

    func restore(_ entries: [HistoryEntry], keepingBoth: Bool = false) async {
        guard !isWorking else { return }
        // Nothing may show a file that is about to move (PRV-SAFE-010).
        isPreviewing = false
        isWorking = true
        defer { isWorking = false }
        await attempt { executor in
            let result = try await executor.restore(entries, keepingBoth: keepingBoth)
            func skipped(_ problem: Problem) -> [HistoryEntry] {
                result.lines.filter { $0.outcome == .skipped(problem) }.map(\.subject)
            }
            let taken = skipped(.placeTaken)
            self.recreatedFolders = result.lines.contains(where: \.recreatedFolder)
            self.detachedWorktrees = result.lines.contains(where: \.isDetached)
            self.conflict =
                taken.isEmpty
                ? nil
                : Conflict(
                    entries: taken,
                    waiting: skipped(.worktreeNotRestored),
                    restored: result.doneCount,
                    total: result.lines.count
                )
            if let error = result.journalError { throw error }
        }
    }

    /// - Returns: `nil` when nothing was started.
    func trash(
        _ items: [Item],
        progress: @escaping @Sendable (OperationProgress) async -> Void
    ) async -> OperationResult<Item>? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        var result: OperationResult<Item>?
        await attempt { executor in
            result = try await executor.trash(items, progress: progress)
            if let error = result?.journalError { throw error }
        }
        return result
    }

    /// - Returns: `nil` when nothing was started.
    func sort(_ moves: [SortMove]) async -> OperationResult<SortMove>? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        var result: OperationResult<SortMove>?
        await attempt { executor in
            result = try await executor.sort(moves)
            if let error = result?.journalError { throw error }
        }
        return result
    }

    /// Throws when Docker is off or another context is current now.
    /// - Returns: `nil` when nothing was started.
    func deleteFromDocker(
        _ items: [DockerItem],
        context: String,
        progress: @escaping @Sendable (OperationProgress) async -> Void
    ) async throws(DockerUnavailable) -> OperationResult<DockerItem>? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        var result: OperationResult<DockerItem>?
        var unavailable: DockerUnavailable?
        await attempt { executor in
            do {
                result = try await executor.removeFromDocker(items, context: context, progress: progress)
            } catch let error as DockerUnavailable {
                unavailable = error
            }
            if let error = result?.journalError { throw error }
        }
        if let unavailable { throw unavailable }
        return result
    }

    /// Also what the sections know from the last scans: the next change would write it to the disk again.
    func erase(_ cleaning: [CleaningModel], _ docker: DockerModel) async {
        guard !isWorking, !docker.isBusy, !cleaning.contains(where: \.isBusy) else { return }
        isWorking = true
        defer { isWorking = false }
        await attempt { executor in
            try await executor.eraseHistory()
            for section in cleaning { section.forget() }
            docker.forget()
        }
    }

    /// Edit › Undo puts the last operation back, also after a restart. There is no redo (FR-504).
    private func registerUndo() {
        // The window shares it with text fields: after a plain reload, Undo must still undo typing.
        guard lastUndoable?.id != registeredUndo else { return }
        registeredUndo = lastUndoable?.id
        // Removing only this target can leave an empty group, and then Undo stays enabled for nothing.
        undoManager?.removeAllActions()
        guard let lastUndoable else { return }
        undoManager?.registerUndo(withTarget: self) { model in
            model.registeredUndo = nil
            Task { await model.restore(lastUndoable.entries) }
        }
        undoManager?.setActionName(
            lastUndoable.kind == .sort ? String(localized: "Sort Files") : String(localized: "Move to Trash")
        )
    }

    #if DEBUG
        func fillWithDemo(home: String) async { await attempt { try await DemoData.fill($0, home: home) } }
    #endif

    private func attempt(_ action: (Executor) async throws -> Void) async {
        do {
            let executor = try await openExecutor()
            try await action(executor)
            operations = try await executor.history()
            isUnavailable = false
        } catch is Executor.Busy {
            // Another action is running. The screen reloads when it ends.
        } catch {
            opening = nil
            isUnavailable = true
        }
        // Using Undo removes the action even when nothing was put back.
        registerUndo()
    }

    private func openExecutor() async throws -> Executor {
        if let opening { return try await opening.value }
        let make = makeExecutor
        let task = Task.detached { try make() }
        opening = task
        return try await task.value
    }
}
