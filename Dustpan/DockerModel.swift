import AppKit
import DustpanExecution
import DustpanModel
import DustpanScan
import Observation

/// What Docker keeps on this Mac and what the user wants to delete. Nothing here can be put back.
@Observable
final class DockerModel: PreviewList, CheckList {
    typealias Row = DockerContent.Row

    /// What the sheet lists and what the action takes. Volumes are never mixed with the rest (FR-205).
    struct Confirmation: Identifiable {
        let id = UUID()
        /// The Docker the rows came from. Another one may be current by the time the user decides (FR-201).
        var context: String
        var rows: [Row]
        var items: [DockerItem] { rows.flatMap(\.items) }
        var isVolumes: Bool { items.allSatisfy { $0.kind == .volume } }
    }

    struct Summary {
        var deleted: [DockerItem]
        var total: Int
        /// Dry run.
        var shown = 0
        /// Docker went off or another context became current, so nothing was even tried.
        var isUnavailable = false
        /// The first of the reasons. Objects without a row have no other place for it.
        var reason: Failure?
        var size: Int64 { deleted.totalSize }
    }

    /// Why an object stayed: a problem, or `nil` when the result is not known.
    struct Failure { var problem: Problem? }

    /// `nil` until the first check.
    private(set) var state: DockerState?
    private(set) var content: DockerContent?
    private(set) var scannedAt: Date?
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
    var focused: Row.ID?
    var isPreviewing = false
    var previewRequests = 0

    private struct Saved: Codable {
        var content: DockerContent?
        var scannedAt: Date
    }

    private let workspace: Workspace
    private var task: Task<Void, Never>?

    init(_ workspace: Workspace) {
        self.workspace = workspace
        workspace.preferences.observe { [weak self] in self?.loadSaved($0) }
        loadSaved(workspace.preferences.current)
    }

    /// Before the consent nothing is read (TERMS-001).
    private func loadSaved(_ preferences: Preferences) {
        guard preferences.hasAcceptedTerms, scannedAt == nil, !isScanning else { return }
        // Shown at once after a restart. Every object is checked again before it goes.
        guard let data = try? Data(contentsOf: workspace.saved("docker")),
            let saved = try? JSONDecoder().decode(Saved.self, from: data), let content = saved.content
        else { return }
        // The state stays unknown: Docker may be off by now.
        self.content = content
        scannedAt = saved.scannedAt
    }

    var isBusy: Bool { isWorking || isStarting }
    /// The other sections don't wait for Docker to start (ERR-003).
    var isWorking: Bool { isScanning || isDeleting }
    var rows: [Row] { content?.rows ?? [] }
    var volumes: [Row] { content?.volumes ?? [] }
    var shownRows: [Row] { rows + volumes }
    var isRemoving: Bool { isDeleting }
    var chosen: [Row] { rows.filter { selected.contains($0.id) } }
    var removableSize: Int64 { (rows + volumes).flatMap(\.items).totalSize }

    func toggle(_ row: Row) {
        // A volume has no checkbox, only a button of its own (FR-205).
        guard !isDeleting, rows.contains(where: { $0.id == row.id }) else { return }
        if selected.remove(row.id) == nil { selected.insert(row.id) }
    }

    /// Without volumes: each one has a button and a confirmation of its own (FR-205).
    var canSelectAll: Bool { !isBusy && chosen.count < rows.count }
    var canDeselectAll: Bool { !isBusy && !chosen.isEmpty }

    func selectAll() {
        if canSelectAll { selected.formUnion(rows.map(\.id)) }
    }

    func deselectAll() {
        if canDeselectAll { selected = [] }
    }

    func confirmSelection() {
        guard !chosen.isEmpty else { return }
        confirm(chosen)
    }

    func confirm(_ rows: [Row]) {
        guard !isBusy, let content else { return }
        confirmation = Confirmation(context: content.context, rows: rows)
    }

    // MARK: Scan

    /// Only the user starts it (FR-009).
    func scan() {
        guard !isBusy, workspace.preferences.current.hasAcceptedTerms else { return }
        failures = [:]
        summary = nil
        isScanning = true
        task = Task(priority: .utility) {
            await reload()
            isScanning = false
        }
    }

    private func reload() async {
        let result = await workspace.dockerScanner.scan()
        guard !Task.isCancelled else { return }
        state = result.state
        content = result.content
        scannedAt = .now
        selected.formIntersection(rows.map(\.id))
        // Without content the old one must not come back after a restart. When it fails, the next launch starts empty.
        try? workspace.save(Saved(content: content, scannedAt: .now), of: "docker")
    }

    /// Only after the user's click: containers may start with it (FR-200).
    func start() {
        guard !isBusy, state == .notRunning else { return }
        isStarting = true
        task = Task {
            defer { isStarting = false }
            guard await workspace.startDocker() else { return }
            let end = ContinuousClock.now + .seconds(120)
            while ContinuousClock.now < end {
                await reload()
                // On its way up Docker may answer with all kinds of errors.
                switch state {
                case .notRunning, .unavailable: break
                default: return
                }
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Ends the deletion after the current object (FR-701).
    func stop() { task?.cancel() }

    /// As before the first scan.
    func forget() {
        state = nil
        content = nil
        scannedAt = nil
        selected = []
        failures = [:]
        summary = nil
        focused = nil
    }

    // MARK: Deletion

    func delete(_ confirmed: Confirmation, with history: HistoryModel) {
        guard !isBusy else { return }
        isPreviewing = false
        isDeleting = true
        summary = nil
        failures = [:]
        let items = confirmed.items
        task = Task {
            do {
                let result = try await history.deleteFromDocker(items, context: confirmed.context) { step in
                    await self.show(step)
                }
                if let result { finish(items, result) }
            } catch {
                summary = Summary(deleted: [], total: items.count, isUnavailable: true)
            }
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
        summary.reason = result.lines.lazy.compactMap { self.failures[$0.subject.id] }.first
        self.summary = summary
    }
}
