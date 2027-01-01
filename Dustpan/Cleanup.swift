import DustpanExecution
import DustpanModel
import Observation

/// Cleans up what the app suggests in several sections, with one confirmation and as one operation (FR-610).
/// The marks are those of the sections, so nothing is selected here that is not selected there.
@Observable
final class Cleanup {
    typealias Part = (model: CleaningModel, rows: [Finding])

    /// In the order of the tabs.
    let models: [CleaningModel]
    /// Nothing else may change the marks that the sheet shows (FR-010).
    var isConfirming = false { didSet { for model in models { model.isInCleanup = isConfirming } } }
    private(set) var isCleaning = false
    /// Appears only when the work takes longer than a moment (FR-702).
    private(set) var progress: CleaningModel.Progress?
    private(set) var summary: CleaningModel.Summary?
    /// Rows that stayed. Their sections say why.
    private(set) var failures = 0
    private var task: Task<Void, Never>?

    init(_ models: [CleaningModel]) { self.models = models }

    var isBusy: Bool { isCleaning || models.contains(where: \.isBusy) }
    var hasOffers: Bool { models.contains(where: \.hasOffers) }

    /// Exactly what the action takes. An app goes before its chosen leftovers.
    var picked: [Part] {
        let parts = models.map { model -> Part in
            let rows = model.offered.filter { model.selected.contains($0.id) }
            return (model, rows.flatMap { [$0] + leftovers(of: $0, in: model) })
        }
        let whole = Set(parts.flatMap(\.rows).withoutNested.map(\.id))
        return parts.map { ($0.model, $0.rows.filter { whole.contains($0.id) }) }.filter { !$0.rows.isEmpty }
    }

    /// Those that the user picked in Apps.
    func leftovers(of app: Finding, in model: CleaningModel) -> [Finding] {
        model.leftovers(of: app).filter { $0.canBeRemoved && model.selected.contains($0.id) }
    }

    func canStart(with history: HistoryModel) -> Bool {
        hasOffers && !isBusy && !history.isWorking && !history.isUnavailable
    }

    /// The result, until everything is back or something else was done since.
    func result(in history: HistoryModel) -> CleaningModel.Summary? {
        // Without the operation the history broke on the way, and this is the only place that says what has moved.
        guard let summary, let operation = summary.operation else { return summary }
        let isCurrent = summary.moved.isEmpty ? history.newest == operation : history.undoable(operation) != nil
        return isCurrent ? summary : nil
    }

    /// Ends after the current item (FR-701).
    func stop() { task?.cancel() }

    /// A new scan makes the result old, and the sheet must not change while the user reads it.
    func scanStarted() {
        isConfirming = false
        summary = nil
    }

    func clean(with history: HistoryModel) {
        let parts = picked
        guard !parts.isEmpty, canStart(with: history) else { return }
        isCleaning = true
        summary = nil
        let before = parts.map { $0.model.begin($0.rows, isPart: true) }
        let whole = models.reduce(0) { $0 + $1.removableSize }
        task = Task {
            let rows = parts.flatMap(\.rows)
            let items = rows.flatMap(\.items)
            let owners = rows.flatMap { row in row.items.map { _ in row.id } }
            let start = ContinuousClock.now
            let delayed = Task {
                try await Task.sleep(for: .seconds(0.3))
                if isCleaning, progress == nil { progress = .init(total: rows.count, current: owners.first) }
            }
            let result = await history.trash(items) { step in
                await self.show(step, owners: owners, since: start)
            }
            delayed.cancel()
            if let result {
                var lines = result.lines[...]
                var gone: Set<String> = []
                for (part, before) in zip(parts, before) {
                    let count = part.rows.reduce(0) { $0 + $1.items.count }
                    // Without the operation: a section must not put back what belongs to the others.
                    gone.formUnion(part.model.finish(part.rows, lines.prefix(count), nil, before: before))
                    lines = lines.dropFirst(count)
                }
                for model in models { model.drop(gone) }
                failures = parts.reduce(0) { $0 + $1.model.failures.count }
                let summaries = parts.compactMap(\.model.summary)
                var summary = CleaningModel.Summary(
                    moved: summaries.flatMap(\.moved),
                    total: rows.count,
                    operation: history.newest
                )
                summary.shown = summaries.reduce(0) { $0 + $1.shown }
                summary.leftovers = summaries.reduce(0) { $0 + $1.leftovers }
                summary.before = whole
                self.summary = summary
            }
            for part in parts { part.model.end() }
            progress = nil
            isCleaning = false
        }
    }

    private func show(_ step: OperationProgress, owners: [Finding.ID], since start: ContinuousClock.Instant) {
        guard start.duration(to: .now) > .seconds(0.3) else { return }
        progress = .init(step, owners: owners)
    }
}
