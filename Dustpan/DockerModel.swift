import AppKit
import DustpanExecution
import DustpanModel
import DustpanScan
import Observation

/// What Docker keeps on this Mac and what the user wants to delete. Nothing here can be put back.
@Observable
final class DockerModel: PreviewList, CheckList, Searchable {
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
        let id = UUID()
        var deleted: [DockerItem]
        var total: Int
        /// Dry run.
        var shown = 0
        /// Docker went off or another context became current, so nothing was even tried.
        var isUnavailable = false
        /// Everything that could be deleted before the action.
        var before: Int64 = 0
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
    /// Nothing is selected by the app: nothing in Docker comes back by itself (FR-208).
    var selected: Set<Row.ID> = []
    var confirmation: Confirmation?
    var focused: Row.ID?
    var isPreviewing = false
    var previewRequests = 0
    var search = ""
    var findRequests = 0
    var order = ListOrder.size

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
        guard preferences.hasAcceptedTerms, scannedAt == nil, state == nil, !isScanning else { return }
        // Shown at once after a restart. Every object is checked again before it goes.
        guard let data = try? Data(contentsOf: workspace.saved("docker")),
            let saved = try? JSONDecoder().decode(Saved.self, from: data), let content = saved.content,
            // A damaged file may still be valid JSON, and sums of impossible sizes would stop the app.
            content.items.allSatisfy({ [$0.size, $0.guaranteedSize].allSatisfy((0...1 << 50).contains) })
        else { return }
        // The state stays unknown: Docker may be off by now.
        self.content = content
        scannedAt = saved.scannedAt
    }

    var isBusy: Bool { isWorking || isStarting }
    /// The other sections don't wait for Docker to start (ERR-003).
    var isWorking: Bool { isScanning || isDeleting }
    var rows: [Row] { order.sorted(content?.rows ?? []) }
    var volumes: [Row] { order.sorted(content?.volumes ?? []) }
    var hasList: Bool { !rows.isEmpty || !volumes.isEmpty }
    var shownRows: [Row] { (rows + volumes).filter(matchesSearch) }
    var isRemoving: Bool { isDeleting }
    var chosen: [Row] { rows.filter { selected.contains($0.id) } }
    /// By the objects too: a group like "3 stopped containers" has names only in its details.
    func matchesSearch(_ row: Row) -> Bool {
        search.isEmpty || ([row.title] + row.items.map(\.title)).contains { $0.localizedStandardContains(search) }
    }
    /// Chosen, but not on the screen because of the search.
    var hiddenCount: Int { chosen.count { !matchesSearch($0) } }
    var removableSize: Int64 { (rows + volumes).flatMap(\.items).totalSize }

    func toggle(_ row: Row) {
        // A volume has no checkbox, only a button of its own (FR-205).
        guard !isDeleting, rows.contains(where: { $0.id == row.id }) else { return }
        if selected.remove(row.id) == nil { selected.insert(row.id) }
    }

    /// Only what is on the screen, and without volumes: each one has a button and a confirmation of its own (FR-205).
    private var selectable: Set<Row.ID> { Set(rows.filter(matchesSearch).map(\.id)) }
    var canSelectAll: Bool { !isBusy && !selectable.isSubset(of: selected) }
    var canDeselectAll: Bool { !isBusy && !chosen.isEmpty }

    func selectAll() {
        if canSelectAll { selected.formUnion(selectable) }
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
        let (start, earlier) = (Date.now, rows)
        let result = await workspace.dockerScanner.scan()
        guard !Task.isCancelled else { return }
        state = result.state
        content = result.content
        // A group may have other objects now, and the user did not choose those.
        let unchanged = rows.filter { row in earlier.first { $0.id == row.id }?.objects == row.objects }
        selected.formIntersection(unchanged.map(\.id))
        switch result.state {
        // It may be back tomorrow. The last list stays in its file, and every object is checked before it goes.
        case .notRunning, .unavailable: return
        default: break
        }
        scannedAt = start
        // When it fails, the next launch has the older one.
        try? workspace.save(Saved(content: content, scannedAt: start), of: "docker")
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
        // The list is read again only after this.
        summary.before = removableSize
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

extension DockerContent.Row {
    /// What the row stands for, without the sizes: they depend on other objects too.
    fileprivate var objects: Set<[AnyHashable]> {
        Set(items.map { [$0.id, $0.createdAt, $0.stoppedAt, $0.tags, $0.digests] })
    }
}
