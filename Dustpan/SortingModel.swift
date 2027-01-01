import DustpanExecution
import DustpanModel
import DustpanScan
import Foundation
import Observation

/// Which files of Downloads go to which folders. The user sees every line before it happens (FR-326).
@Observable
final class SortingModel {
    struct Summary {
        var moved: Int
        var total: Int
        /// Dry run.
        var shown: Int
        /// The first of the reasons.
        var problem: Problem?
        /// Only this one can be put back from here.
        var operation: HistoryOperation.ID?
    }

    private(set) var moves: [SortMove] = []
    /// `nil` until the first scan.
    private(set) var plannedAt: Date?
    /// macOS did not let the app look into Downloads (ERR-004).
    private(set) var isUnreadable = false
    private(set) var isPlanning = false
    private(set) var isSorting = false
    private(set) var summary: Summary?
    private(set) var failures: [SortMove.ID: CleaningModel.Failure] = [:]
    /// The tab of Files, next to its two lists.
    var isShown = false
    /// The rule in the open editor.
    var edited: SortRule?

    private let workspace: Workspace
    private var planning: Task<Void, Never>?
    /// Stops the map of the space (SPC-006).
    @ObservationIgnored var willScan: () -> Void = {}

    init(_ workspace: Workspace) {
        self.workspace = workspace
        var used = workspace.preferences.current
        workspace.preferences.observe { [weak self] new in
            defer { used = new }
            if used.sortRules != new.sortRules || used.exclusions != new.exclusions { self?.refresh() }
        }
    }

    /// Only the user starts the first one (FR-009).
    func plan() {
        guard !isSorting else { return }
        summary = nil
        failures = [:]
        update()
    }

    /// After a change of the rules or of the files, when there is a plan already.
    func refresh(from operations: [HistoryOperation] = []) {
        guard plannedAt != nil, !isSorting else { return }
        if operations.first?.kind == .restore { summary = nil }
        update()
    }

    private func update() {
        guard workspace.preferences.current.hasAcceptedTerms else { return }
        willScan()
        planning?.cancel()
        isPlanning = true
        planning = Task(priority: .utility) {
            let moves = try? await workspace.sorter.plan()
            guard !Task.isCancelled else { return }
            self.moves = moves ?? []
            isUnreadable = moves == nil
            plannedAt = .now
            isPlanning = false
        }
    }

    func sort(with history: HistoryModel) {
        guard !moves.isEmpty, !isSorting, !isPlanning else { return }
        isSorting = true
        summary = nil
        failures = [:]
        let moves = moves
        Task {
            if let result = await history.sort(moves) {
                for line in result.lines {
                    switch line.outcome {
                    case .done, .shown: break
                    case .skipped(let problem), .failed(let problem):
                        failures[line.subject.id] = CleaningModel.Failure(problem: problem)
                    case .unknown: failures[line.subject.id] = CleaningModel.Failure(problem: nil)
                    }
                }
                summary = Summary(
                    moved: result.doneCount,
                    total: moves.count,
                    shown: result.lines.count { $0.outcome == .shown },
                    problem: result.lines.lazy.compactMap { self.failures[$0.subject.id]?.problem }.first,
                    operation: history.newest
                )
            }
            isSorting = false
            update()
        }
    }

    /// For the editor: how many files the rule fits now.
    func count(for rule: SortRule) async -> Int { await workspace.sorter.count(for: rule) }
    /// Whether files may go to this folder (FR-325).
    func accepts(_ folder: String) -> Bool { FileSorter.accepts(folder, workspace.settings) != nil }
}
