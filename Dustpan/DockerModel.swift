import AppKit
import DustpanExecution
import DustpanModel
import DustpanScan
import Observation

/// What Docker keeps on this Mac and what the user wants to delete. Nothing here can be put back.
@Observable
final class DockerModel {
    typealias Row = DockerContent.Row

    /// What the sheet lists and what the action takes. Volumes are never mixed with the rest (FR-205).
    struct Confirmation: Identifiable {
        let id = UUID()
        var rows: [Row]
        var items: [DockerItem] { rows.flatMap(\.items) }
        var isVolumes: Bool { items.allSatisfy { $0.kind == .volume } }
    }

    struct Summary {
        var deleted: [DockerItem]
        var total: Int
        /// Dry run.
        var shown = 0
        var size: Int64 { deleted.reduce(0) { $0 + $1.size } }
    }

    /// Why an object stayed: a problem, or `nil` when the result is not known.
    struct Failure { var problem: Problem? }

    /// `nil` until the first check.
    private(set) var state: DockerState?
    private(set) var content: DockerContent?
    private(set) var isScanning = false
    /// Docker Desktop was asked to start and does not answer yet.
    private(set) var isStarting = false
    private(set) var isDeleting = false
    private(set) var progress: OperationProgress?
    private(set) var summary: Summary?
    private(set) var failures: [DockerItem.ID: Failure] = [:]
    /// Empty after every scan: nothing in Docker comes back by itself (FR-208).
    var selected: Set<Row.ID> = []
    var confirmation: Confirmation?

    private let workspace: Workspace
    private var task: Task<Void, Never>?

    init(_ workspace: Workspace) {
        self.workspace = workspace
        // Shown at once after a restart. Every object is checked again before it goes.
        guard let data = try? Data(contentsOf: workspace.savedDocker),
            let saved = try? JSONDecoder().decode(DockerContent.self, from: data)
        else { return }
        state = .ready(context: saved.context)
        content = saved
    }

    var isBusy: Bool { isScanning || isDeleting || isStarting }
    var rows: [Row] { content?.rows ?? [] }
    var volumes: [Row] { content?.volumes ?? [] }
    var chosen: [Row] { rows.filter { selected.contains($0.id) } }
    var removableSize: Int64 { (rows + volumes).reduce(0) { $0 + $1.size } }

    func toggle(_ row: Row) {
        guard !isDeleting else { return }
        if selected.remove(row.id) == nil { selected.insert(row.id) }
    }

    func confirmSelection() {
        guard !chosen.isEmpty, !isBusy else { return }
        confirmation = Confirmation(rows: chosen)
    }

    // MARK: Scan

    /// Only the user starts it (FR-009).
    func scan() {
        guard !isBusy else { return }
        failures = [:]
        summary = nil
        isScanning = true
        task = Task {
            await reload()
            isScanning = false
        }
    }

    private func reload() async {
        let result = await workspace.dockerScanner.scan()
        guard !Task.isCancelled else { return }
        state = result.state
        content = result.content
        selected.formIntersection(rows.map(\.id))
        do {
            try workspace.makeFolder()
            // Without content the old one must not come back after a restart.
            try JSONEncoder().encode(content).write(to: workspace.savedDocker, options: .atomic)
        } catch {
            // Only the next launch starts empty.
        }
    }

    /// Only after the user's click: containers may start with it (FR-200).
    func start() {
        guard !isBusy, state == .notRunning else { return }
        isStarting = true
        task = Task {
            defer { isStarting = false }
            guard await workspace.startDocker() else { return }
            for _ in 0..<60 {
                await reload()
                guard state == .notRunning, !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Ends the deletion after the current object (FR-701).
    func stop() { task?.cancel() }

    // MARK: Deletion

    func delete(_ confirmed: Confirmation, with history: HistoryModel) {
        guard !isBusy, let context = content?.context else { return }
        isDeleting = true
        summary = nil
        failures = [:]
        let items = confirmed.items
        task = Task {
            let result = await history.deleteFromDocker(items, context: context) { step in
                await self.show(step)
            }
            if let result { finish(items, result) }
            progress = nil
            // "Stop" cancelled this task, and the list still has to be read again.
            await Task { await reload() }.value
            isDeleting = false
        }
    }

    private func show(_ step: OperationProgress) { progress = step }

    private func finish(_ items: [DockerItem], _ result: OperationResult<DockerItem>) {
        var summary = Summary(deleted: [], total: items.count)
        for line in result.lines {
            switch line.outcome {
            case .done: summary.deleted.append(line.subject)
            case .shown: summary.shown += 1
            case .skipped(let problem), .failed(let problem):
                failures[line.subject.id] = Failure(problem: problem)
            case .unknown: failures[line.subject.id] = Failure(problem: nil)
            }
        }
        selected = []
        self.summary = summary
    }
}
