import DustpanExecution
import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Observation

/// What the scan found, what the user picked, and how the cleaning goes.
@Observable
final class CleaningModel {
    enum Group: CaseIterable {
        case worktrees, nodeModules, caches

        init(_ kind: ItemKind) {
            self =
                switch kind {
                case .worktree: .worktrees
                case .nodeModules: .nodeModules
                default: .caches
                }
        }
    }

    struct Progress: Equatable {
        /// Counts rows, not folders: a monorepo has several folders in one row.
        var completed = 0
        var total: Int
        var current: Finding.ID?
    }

    struct Summary {
        /// Findings that are gone. Those that were put back leave the list.
        var moved: [Finding]
        var total: Int
        /// Dry run.
        var shown = 0
        /// Worktrees whose folders git could not delete to the end.
        var leftovers = 0

        var size: Int64 { moved.reduce(0) { $0 + $1.size } }
        var hasWorktrees: Bool { moved.contains { $0.kind == .worktree } }
    }

    /// Why a row stayed: a problem, or `nil` when the result is not known.
    struct Failure { var problem: Problem? }

    private struct SavedResult: Codable {
        var findings: [Finding]
        var unreadable: [String]
        var scannedAt: Date
        var isComplete: Bool
    }

    // MARK: State

    private(set) var findings: [Finding] = []
    /// Folders the scan could not look into (FR-601).
    private(set) var unreadable: [String] = []
    private(set) var scannedAt: Date?
    /// `false` when the user stopped the scan (FR-004).
    private(set) var isComplete = true
    private(set) var isScanning = false
    private(set) var checking: String?

    var selected: Set<Finding.ID> = []
    var focused: Finding.ID?
    var group: Group?
    var isConfirming = false
    var showsDetails = true

    private(set) var isCleaning = false
    /// Appears only when the work takes longer than a moment (FR-702).
    private(set) var progress: Progress?
    private(set) var summary: Summary?
    private(set) var failures: [Finding.ID: Failure] = [:]

    var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            workspace.preferences.current = preferences
            if preferences.exclusions != oldValue.exclusions {
                let places = workspace.places
                remove { finding in finding.items.contains { places.contains($0.path) } }
                save()
            }
        }
    }

    let workspace: Workspace
    private var task: Task<Void, Never>?
    /// Everything removed since the scan, to show it again once it is put back.
    private var removed: [Finding] = []
    /// When the first of them went away.
    private var cleanedAt = Date.distantPast
    /// Done, but still on the screen.
    private var waiting: Set<String> = []

    init(_ workspace: Workspace) {
        self.workspace = workspace
        preferences = workspace.preferences.current
        guard let data = try? Data(contentsOf: workspace.savedResult),
            let saved = try? JSONDecoder().decode(SavedResult.self, from: data)
        else { return }
        // An exclusion may have been added after that scan.
        let places = workspace.places
        findings = saved.findings.filter { finding in !finding.items.contains { places.contains($0.path) } }
        unreadable = saved.unreadable
        scannedAt = saved.scannedAt
        isComplete = saved.isComplete
        selected = Set(findings.filter(\.isPreselected).map(\.id))
    }

    // MARK: Lists

    var isBusy: Bool { isScanning || isCleaning }
    var needsSetup: Bool { preferences.projectFolders == nil }

    func rows(of group: Group) -> [Finding] {
        self.group == nil || self.group == group ? sorted(group) : []
    }

    private func sorted(_ group: Group) -> [Finding] {
        findings.filter { Group($0.kind) == group }.sorted { first, second in
            if first.canBeRemoved != second.canBeRemoved { return first.canBeRemoved }
            return first.size == second.size ? first.id < second.id : first.size > second.size
        }
    }

    var removable: [Finding] { findings.filter(\.canBeRemoved) }
    /// Without anything counted twice (FR-003).
    var removableSize: Int64 { removable.withoutNested.reduce(0) { $0 + $1.size } }
    /// Exactly what the confirmation lists and the action takes.
    var chosen: [Finding] {
        Group.allCases.flatMap(sorted).filter { $0.canBeRemoved && selected.contains($0.id) }.withoutNested
    }
    var focusedFinding: Finding? { findings.first { $0.id == focused } }

    /// Trying again is no use: the scan itself is out of date (ERR-002).
    var needsNewScan: Bool {
        !failures.isEmpty
            && failures.values.allSatisfy { [.changed, .reasonExpired, .missing, nil].contains($0.problem) }
    }

    func toggle(_ finding: Finding) {
        guard finding.canBeRemoved, !isCleaning else { return }
        if selected.remove(finding.id) == nil { selected.insert(finding.id) }
    }

    func exclude(_ finding: Finding) {
        guard !isCleaning else { return }
        preferences.exclusions += finding.items.map(\.path)
    }

    // MARK: Scan

    /// Only the user starts it (FR-009).
    func scan() {
        guard !isBusy else { return }
        isScanning = true
        findings = []
        unreadable = []
        selected = []
        removed = []
        failures = [:]
        summary = nil
        focused = nil
        isComplete = false
        scannedAt = .now
        task = Task {
            for await event in workspace.scanner.scan() {
                switch event {
                case .checking(let path): checking = path
                case .unreadable(let path): unreadable.append(path)
                case .finding(let finding):
                    findings.append(finding)
                    if finding.isPreselected { selected.insert(finding.id) }
                }
            }
            isComplete = !Task.isCancelled
            checking = nil
            isScanning = false
            save()
        }
    }

    /// Ends the scan, or the cleaning after the current item (FR-701).
    func stop() { task?.cancel() }

    // MARK: Cleaning

    func clean(with history: HistoryModel) {
        let chosen = chosen
        guard !chosen.isEmpty, !isBusy else { return }
        isCleaning = true
        if removed.isEmpty { cleanedAt = .now }
        summary = nil
        failures = [:]
        task = Task {
            let items = chosen.flatMap(\.items)
            /// The row every item belongs to.
            let owners = chosen.flatMap { finding in finding.items.map { _ in finding.id } }
            let delayed = Task {
                try await Task.sleep(for: .seconds(0.3))
                if isCleaning, progress == nil { progress = Progress(total: chosen.count, current: owners.first) }
            }
            let start = ContinuousClock.now
            let result = await history.trash(items) { step in
                await self.show(step, items: items, owners: owners, since: start)
            }
            delayed.cancel()
            if let result { finish(chosen, result) }
            waiting = []
            progress = nil
            isCleaning = false
            save()
        }
    }

    private func finish(_ chosen: [Finding], _ result: OperationResult<Item>) {
        // By position: the executor resolves paths, so they may differ. What is not in the result was not started.
        var lines = result.lines[...]
        var done: Set<String> = []
        var summary = Summary(moved: [], total: chosen.count)
        for finding in chosen {
            let own = Array(zip(finding.items, lines))
            lines = lines.dropFirst(own.count)
            var gone = finding
            gone.items = own.filter { $1.outcome == .done }.map { $0.0 }
            done.formUnion(gone.items.map(\.path))
            if !gone.items.isEmpty { removed.append(gone) }
            if own.contains(where: { $1.hasLeftovers }) { summary.leftovers += 1 }
            for (_, line) in own {
                switch line.outcome {
                case .done, .shown: break
                case .skipped(let problem), .failed(let problem): failures[finding.id] = Failure(problem: problem)
                case .unknown: failures[finding.id] = Failure(problem: nil)
                }
            }
            if gone.items.count == finding.items.count {
                summary.moved.append(finding)
            } else if failures[finding.id] == nil, own.contains(where: { $1.outcome == .shown }) {
                summary.shown += 1
            }
        }
        hide(done)
        self.summary = summary
        if focusedFinding == nil { focused = chosen.first { failures[$0.id] != nil }?.id }
    }

    /// Rows leave as they are done, in groups when there are many (FR-703).
    private func show(
        _ step: OperationProgress,
        items: [Item],
        owners: [Finding.ID],
        since start: ContinuousClock.Instant
    ) {
        if step.completed > 0, step.last == .done { waiting.insert(items[step.completed - 1].path) }
        guard start.duration(to: .now) > .seconds(0.3) else { return }
        let current = step.completed < owners.count ? owners[step.completed] : nil
        let finished = Set(owners.prefix(step.completed)).subtracting([current].compactMap(\.self))
        progress = Progress(completed: finished.count, total: Set(owners).count, current: current)
        let portion = items.count > 30 ? items.count / 10 : 1
        if waiting.count >= portion || current == nil {
            hide(waiting)
            waiting = []
        }
    }

    /// Everything inside a removed folder is gone with it.
    private func hide(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for index in findings.indices.reversed() {
            var finding = findings[index]
            finding.items.removeAll { item in paths.contains { item.path == $0 || item.path.hasPrefix($0 + "/") } }
            if finding.items.isEmpty {
                selected.remove(findings[index].id)
                findings.remove(at: index)
            } else {
                findings[index] = finding
            }
        }
    }

    private func remove(_ matches: (Finding) -> Bool) {
        findings.removeAll(where: matches)
        selected.formIntersection(findings.map(\.id))
    }

    /// Shows what the user put back, here or in History.
    /// The history knows that, not the disk: a tool may have made a cache of the same name again.
    func refresh(from operations: [HistoryOperation]) {
        guard !isBusy, !removed.isEmpty else { return }
        var places: [String: Date] = [:]
        for operation in operations where operation.kind == .restore {
            for entry in operation.entries where entry.state == .done {
                places[entry.originalPath] = max(entry.updatedAt, places[entry.originalPath] ?? .distantPast)
            }
        }
        var stillGone: [Finding] = []
        for var finding in removed {
            let back = finding.items.compactMap { item -> Item? in
                guard let path = ResolvedPath.resolve(item.path), places[path] ?? .distantPast > cleanedAt,
                    let status = try? FileStatus(path: path)
                else { return nil }
                var item = item
                // The restored worktree is a new folder.
                item.identity = status.identity
                return item
            }
            guard !back.isEmpty else {
                stillGone.append(finding)
                continue
            }
            summary?.moved.removeAll { $0.id == finding.id }
            finding.items = back
            if let index = findings.firstIndex(where: { $0.id == finding.id }) {
                let paths = Set(back.map(\.path))
                findings[index].items = back + findings[index].items.filter { !paths.contains($0.path) }
            } else {
                findings.append(finding)
            }
        }
        guard stillGone.count != removed.count else { return }
        removed = stillGone
        if summary?.moved.isEmpty == true { summary = nil }
        save()
    }

    /// For the next launch. The rules are checked again before any action, so an old result does no harm.
    private func save() {
        guard let scannedAt, !isScanning else { return }
        let result = SavedResult(
            findings: findings,
            unreadable: unreadable,
            scannedAt: scannedAt,
            isComplete: isComplete
        )
        try? workspace.makeFolder()
        try? JSONEncoder().encode(result).write(to: workspace.savedResult, options: .atomic)
    }
}
