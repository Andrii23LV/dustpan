import DustpanExecution
import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Observation

/// What the scan of one section found, what the user picked, and how the cleaning goes.
@Observable
final class CleaningModel: PreviewList, CheckList, Searchable {
    typealias Row = Finding

    nonisolated enum Section: String { case development, files, apps }

    /// In the order of the action: leftovers go after their apps.
    enum Group: CaseIterable {
        case worktrees, nodeModules, caches, oldFiles, duplicates, apps, unknownApps, leftovers

        init(_ finding: Finding) {
            self =
                switch (finding.kind, finding.reason) {
                case (_, .leftover): .leftovers
                case (_, .duplicate): .duplicates
                case (.app, .launchUnknown): .unknownApps
                case (.app, .notLaunched): .apps
                case (.worktree, _): .worktrees
                case (.nodeModules, _): .nodeModules
                case (.cache, _): .caches
                default: .oldFiles
                }
        }
    }

    struct Progress: Equatable {
        /// Counts rows, not folders: a monorepo has several folders in one row.
        var completed = 0
        var total: Int
        var current: Finding.ID?

        init(total: Int, current: Finding.ID?) {
            self.total = total
            self.current = current
        }

        /// - Parameter owners: the row every item belongs to.
        init(_ step: OperationProgress, owners: [Finding.ID]) {
            let current = step.completed < owners.count ? owners[step.completed] : nil
            completed = Set(owners.prefix(step.completed)).subtracting([current].compactMap(\.self)).count
            total = Set(owners).count
            self.current = current
        }
    }

    struct Summary {
        let id = UUID()
        /// Findings that are gone. Those that were put back leave the list.
        var moved: [Finding]
        var total: Int
        /// Only this one can be put back from here.
        var operation: HistoryOperation.ID?
        /// Dry run.
        var shown = 0
        /// Worktrees whose folders git could not delete to the end.
        var leftovers = 0
        /// Everything that was suggested or chosen before the action.
        var before: Int64 = 0

        var size: Int64 { moved.reduce(0) { $0 + $1.size } }
        var hasWorktrees: Bool { moved.contains { $0.kind == .worktree } }
    }

    /// Why a row stayed: a problem, or `nil` when the result is not known.
    struct Failure { var problem: Problem? }

    struct SavedResult: Codable {
        var findings: [Finding]
        var unreadable: [String]
        var scannedAt: Date
        var isComplete: Bool
    }

    // MARK: State

    private(set) var findings: [Finding] = [] {
        didSet { knownSize = nil }
    }
    /// The title bar needs the size on every change of the window, even when only the focus moves.
    @ObservationIgnored private var knownSize: Int64?
    /// Folders the scan could not look into (FR-601).
    private(set) var unreadable: [String] = []
    private(set) var scannedAt: Date?
    /// `false` when the user stopped the scan (FR-004).
    private(set) var isComplete = true
    /// The user stopped the last scan, and what the one before it found is back.
    private(set) var isEarlierResult = false
    /// Apps came or went after the scan, so what it says about installers may be old.
    private(set) var isAppListOld = false
    private(set) var isScanning = false
    private(set) var checking: String?
    /// From 0 to 1.
    private(set) var scanProgress = 0.0

    var selected: Set<Finding.ID> = []
    var focused: Finding.ID?
    var group: Group?
    var isConfirming = false
    /// The sheet of the overview shows the same marks.
    var isInCleanup = false
    var showsDetails = true
    var search = ""
    var findRequests = 0
    var order = ListOrder.size
    /// The preview window is open for the focused row.
    var isPreviewing = false
    var previewRequests = 0

    private(set) var isCleaning = false
    /// Only a part of the cleanup from the overview, which tells the result itself (FR-610).
    private(set) var isPart = false
    /// Appears only when the work takes longer than a moment (FR-702).
    private(set) var progress: Progress?
    private(set) var summary: Summary?
    private(set) var failures: [Finding.ID: Failure] = [:] {
        didSet { knownSize = nil }
    }

    var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            workspace.preferences.publish(preferences)
            if preferences.hasAcceptedTerms, !oldValue.hasAcceptedTerms { loadSaved() }
            if preferences.exclusions != oldValue.exclusions {
                let places = workspace.places
                remove { finding in finding.items.contains { places.contains($0.path) } }
                save()
            }
        }
    }

    let workspace: Workspace
    let section: Section
    private var task: Task<Void, Never>?
    /// Everything removed since the scan, to show it again once it is put back.
    private var removed: [Finding] = []
    /// When the first of them went away.
    private var cleanedAt = Date.distantPast
    /// Done, but still on the screen.
    private var waiting: Set<String> = []

    init(_ workspace: Workspace, section: Section = .development) {
        self.workspace = workspace
        self.section = section
        preferences = workspace.preferences.current
        workspace.preferences.observe { [weak self] in self?.preferences = $0 }
        // The tabs of Files are separate lists, not a filter.
        if section == .files { group = .oldFiles }
        if preferences.hasAcceptedTerms { loadSaved() }
    }

    /// The last result. Before the consent nothing is read, not even this (TERMS-001).
    private func loadSaved() {
        guard let data = try? Data(contentsOf: workspace.saved(section.rawValue)),
            let saved = try? JSONDecoder().decode(SavedResult.self, from: data)
        else { return }
        // An exclusion may have been added after that scan.
        let places = workspace.places
        findings = saved.findings.filter { finding in
            finding.isWhole && !finding.items.contains { places.contains($0.path) }
        }
        unreadable = saved.unreadable
        scannedAt = saved.scannedAt
        isComplete = saved.isComplete
        selected = Set(findings.filter(\.isPreselected).map(\.id))
        checkAppList()
    }

    func checkAppList() {
        guard section == .files, let scannedAt else { return }
        isAppListOld = workspace.appsChanged(since: scannedAt)
    }

    /// What a stopped scan left in the section (FR-004).
    var stopNote: LocalizedStringResource? {
        guard !isScanning, scannedAt != nil else { return nil }
        if isEarlierResult { return "Scan stopped. Showing the earlier results." }
        return isComplete ? nil : "Scan stopped. Showing what was found so far."
    }

    // MARK: Lists

    var isBusy: Bool { isScanning || isCleaning }
    var needsSetup: Bool { needsConsent || preferences.projectFolders == nil }
    var needsConsent: Bool { !preferences.hasAcceptedTerms }

    func acceptTerms() {
        var new = preferences
        new.acceptedTerms = TermsDocument.version
        new.acceptedTermsAt = .now
        preferences = new
    }

    func rows(of group: Group) -> [Finding] {
        guard self.group == nil || self.group == group else { return [] }
        return listed(group).filter(matchesSearch)
    }

    private func matchesSearch(_ finding: Finding) -> Bool {
        guard !search.isEmpty else { return true }
        // Every app has "Applications" in its path.
        let paths =
            section == .apps ? [] : finding.items.map(\.path) + [finding.duplicate?.kept.path].compactMap(\.self)
        return ([finding.title] + paths.map { $0.shortened(home: workspace.home) })
            .contains { $0.localizedStandardContains(search) }
    }

    /// Exactly what is on the screen, from top to bottom.
    var shownRows: [Finding] { Group.allCases.flatMap(rows) }

    /// Everything the section lists now, whatever its filter.
    var rows: [Finding] { (section == .files ? [group ?? .oldFiles] : Group.allCases).flatMap(listed) }

    /// Leftovers of an app from the list are shown in its details, not as rows.
    private func listed(_ group: Group) -> [Finding] {
        sorted(group).filter { finding in finding.owner == nil || !findings.contains { $0.id == finding.owner } }
    }

    private func sorted(_ group: Group) -> [Finding] {
        order.sorted(findings.filter { Group($0) == group && !isOrphan($0) })
    }

    var removable: [Finding] {
        // What a blocked app keeps in Library stays with it.
        let blocked = Set(findings.filter { !$0.canBeRemoved }.map(\.id))
        return findings.filter { $0.canBeRemoved && !isOrphan($0) && !blocked.contains($0.owner ?? "") }
    }
    var suggested: [Finding] {
        // Without a date an app may be picked but is not suggested, so neither is what it left (FR-401).
        let unknown = Set(findings.filter { $0.reason == .launchUnknown }.map(\.id))
        return removable.filter { !unknown.contains($0.id) && !unknown.contains($0.owner ?? "") }.withoutNested
    }
    /// What the overview offers to clean up at once (FR-610).
    var offered: [Finding] {
        // An old file with copies is in both tabs of Files. Here only its group is, or all the copies could be picked.
        let copies = Set(findings.filter(\.canBeRemoved).flatMap { $0.duplicate == nil ? [] : $0.copies.map(\.path) })
        let groups = Dictionary(
            grouping: findings.filter { finding in
                canBeOffered(finding) && (finding.duplicate != nil || !copies.contains(finding.items[0].path))
            },
            by: Group.init
        )
        return Group.allCases.flatMap { order.sorted(groups[$0] ?? []) }
    }
    /// A file that is left out has its group in the list, so this is enough.
    var hasOffers: Bool { findings.contains(where: canBeOffered) }

    private func canBeOffered(_ finding: Finding) -> Bool {
        finding.canBeRemoved && finding.owner == nil && finding.reason != .launchUnknown
    }

    /// Without anything counted twice (FR-003): an old file may be a duplicate too.
    var removableSize: Int64 {
        // Read first, so that a view with the known size is updated too.
        _ = (findings, failures)
        if let knownSize { return knownSize }
        var seen: Set<String> = []
        let size = suggested.flatMap(\.items)
            .reduce(0) { $0 + (seen.insert($1.path).inserted ? $1.size : 0) }
        knownSize = size
        return size
    }
    /// Exactly what the confirmation lists and the action takes. In Files only from the open tab.
    var chosen: [Finding] {
        let groups = section == .files ? [group ?? .oldFiles] : Group.allCases
        return groups.flatMap(sorted).filter { $0.canBeRemoved && selected.contains($0.id) }.withoutNested
    }
    /// Chosen, but not on the screen because of the search or the filter. Leftovers are in no list anyway.
    var hiddenCount: Int {
        let shown = Set(shownRows.map(\.id))
        return chosen.count { $0.owner == nil && !shown.contains($0.id) }
    }
    /// Only what the user has confirmed and what did not work then (ERR-001).
    var retried: [Finding] {
        // Leftovers that were not started go with their app: without it nobody would find them again.
        Group.allCases.flatMap(sorted)
            .filter { finding in
                finding.canBeRemoved && selected.contains(finding.id)
                    && (failures[finding.id] != nil || finding.owner.map { failures[$0] != nil } == true)
            }
            .withoutNested
    }
    /// The details and the preview must not describe a row that is not on the screen.
    var focusedFinding: Finding? {
        findings.first { $0.id == focused && (group == nil || Group($0) == group) && matchesSearch($0) }
    }

    var focusedRow: Finding? { focusedFinding }
    var isRemoving: Bool { isCleaning }

    /// Trying again is no use: the scan itself is out of date (ERR-002).
    var needsNewScan: Bool {
        !failures.isEmpty
            && failures.values.allSatisfy { [.changed, .reasonExpired, .missing, nil].contains($0.problem) }
    }

    func toggle(_ finding: Finding) {
        guard finding.canBeRemoved, !isCleaning else { return }
        if selected.remove(finding.id) == nil {
            // Leftovers never go without their app (FR-431).
            if let app = findings.first(where: { $0.id == finding.owner }) {
                guard app.canBeRemoved else { return }
                selected.insert(app.id)
            }
            selected.insert(finding.id)
        } else {
            selected.subtract(leftovers(of: finding).map(\.id))
        }
    }

    /// Only what is on the screen. Leftovers of apps may hold settings, so they are picked one by one (FR-010).
    private var selectable: Set<Finding.ID> {
        Set(shownRows.filter { $0.canBeRemoved && $0.owner == nil }.map(\.id))
    }

    /// The confirmation must remove what the user read there, and a scan goes on selecting what it finds.
    private var canChangeAll: Bool { !isBusy && !isConfirming && !isInCleanup }
    var canSelectAll: Bool { canChangeAll && !selectable.isSubset(of: selected) }
    var canDeselectAll: Bool { canChangeAll && !chosen.isEmpty }

    func selectAll() {
        if canChangeAll { selected.formUnion(selectable) }
    }

    /// Everything the action would take, also what the filter or the search hides.
    func deselectAll() {
        guard canChangeAll else { return }
        // The other tab of Files has a selection of its own.
        if section == .files { selected.subtract(rows.map(\.id)) } else { selected = [] }
    }

    /// What the app keeps in Library, largest first.
    func leftovers(of app: Finding) -> [Finding] {
        findings.filter { $0.owner == app.id }.sorted { ($0.size, $1.id) > ($1.size, $0.id) }
    }

    /// The app is gone, and nobody tried to move this one. It matters again when the app is put back.
    private func isOrphan(_ finding: Finding) -> Bool {
        guard let owner = finding.owner, failures[finding.id] == nil else { return false }
        return !findings.contains { $0.id == owner }
    }

    /// Another copy stays instead (FR-304).
    func keep(_ item: Item, in finding: Finding) {
        guard !isBusy, let index = findings.firstIndex(where: { $0.id == finding.id }) else { return }
        findings[index] = findings[index].keeping(item)
        // Other files would go now, so the earlier confirmation is not for them.
        failures[finding.id] = nil
        save()
    }

    func exclude(_ finding: Finding) {
        guard !isCleaning else { return }
        preferences.exclusions += finding.items.map(\.path)
    }

    // MARK: Scan

    /// Stops the map of the space: they never read the disk at the same time (SPC-006).
    @ObservationIgnored var willScan: () -> Void = {}

    /// Only the user starts it (FR-009).
    func scan() {
        guard !isBusy, !needsConsent else { return }
        willScan()
        let earlier = scannedAt.map { Earlier(self, scannedAt: $0) }
        forget()
        isScanning = true
        isComplete = false
        scannedAt = .now
        task = Task {
            for await event in workspace.scan(section) {
                switch event {
                case .checking(let path): checking = path
                case .progress(let part): scanProgress = part
                case .unreadable(let path): unreadable.append(path)
                case .finding(let finding):
                    let finding = earlier?.withChosenCopy(finding) ?? finding
                    findings.append(finding)
                    if earlier?.isSelected(finding) ?? finding.isPreselected { selected.insert(finding.id) }
                }
            }
            if Task.isCancelled, let earlier { show(earlier) } else { isComplete = !Task.isCancelled }
            // Leftovers never go without their app (FR-431), and the app may have lost its mark.
            let apps = selected
            selected = Set(findings.filter { apps.contains($0.id) && apps.contains($0.owner ?? $0.id) }.map(\.id))
            checking = nil
            isScanning = false
            checkAppList()
            save()
        }
    }

    /// What the section showed before a scan. A stopped scan gives it back (FR-004).
    private struct Earlier {
        let scannedAt: Date
        let isComplete: Bool
        let findings: [Finding]
        let unreadable: [String]
        let selected: Set<Finding.ID>
        let focused: Finding.ID?
        let removed: [Finding]
        let failures: [Finding.ID: Failure]
        let summary: Summary?
        private let known: [Finding.ID: Finding]

        init(_ model: CleaningModel, scannedAt: Date) {
            self.scannedAt = scannedAt
            isComplete = model.isComplete
            findings = model.findings
            unreadable = model.unreadable
            selected = model.selected
            focused = model.focused
            removed = model.removed
            failures = model.failures
            summary = model.summary
            known = Dictionary(model.findings.map { ($0.id, $0) }) { first, _ in first }
        }

        /// The scanner picks the copy that stays by its own rules, and the user may have picked another (FR-304).
        func withChosenCopy(_ finding: Finding) -> Finding {
            guard let kept = known[finding.id]?.duplicate?.kept,
                let copy = finding.items.first(where: { $0.path == kept.path && $0.identity == kept.identity })
            else { return finding }
            return finding.keeping(copy)
        }

        /// A row that is as it was keeps its mark or stays without one. A changed one loses it, a new one gets its usual.
        func isSelected(_ finding: Finding) -> Bool {
            guard let old = known[finding.id] else { return finding.isPreselected }
            return finding.canBeRemoved && old.hasSameObjects(as: finding) && selected.contains(finding.id)
        }
    }

    private func show(_ earlier: Earlier) {
        // An exclusion may have been added meanwhile.
        let places = workspace.places
        findings = earlier.findings.filter { finding in !finding.items.contains { places.contains($0.path) } }
        unreadable = earlier.unreadable
        selected = earlier.selected
        focused = earlier.focused
        removed = earlier.removed
        failures = earlier.failures
        summary = earlier.summary
        scannedAt = earlier.scannedAt
        isComplete = earlier.isComplete
        isEarlierResult = true
    }

    /// Ends the scan, or the cleaning after the current item (FR-701).
    func stop() { task?.cancel() }

    /// As before the first scan.
    func forget() {
        scanProgress = 0
        findings = []
        unreadable = []
        selected = []
        removed = []
        failures = [:]
        summary = nil
        focused = nil
        isComplete = true
        isEarlierResult = false
        isAppListOld = false
        scannedAt = nil
    }

    // MARK: Cleaning

    func clean(with history: HistoryModel) { clean(chosen, with: history) }
    func retry(with history: HistoryModel) { clean(retried, with: history) }

    private func clean(_ chosen: [Finding], with history: HistoryModel) {
        guard !chosen.isEmpty, !isBusy else { return }
        let before = begin(chosen)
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
            if let result { finish(chosen, result.lines[...], history.newest, before: before) }
            end()
        }
    }

    /// - Returns: the size of everything that was suggested or chosen.
    func begin(_ chosen: [Finding], isPart: Bool = false) -> Int64 {
        // Nothing may hold a file that is about to go.
        isPreviewing = false
        isCleaning = true
        self.isPart = isPart
        if removed.isEmpty { cleanedAt = .now }
        summary = nil
        failures = [:]
        // An app without a known last launch may be chosen but is not in the sum.
        let suggested = Set(suggested.map(\.id))
        return removableSize + chosen.filter { !suggested.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    func end() {
        waiting = []
        progress = nil
        isCleaning = false
        save()
    }

    /// - Returns: the paths that are gone.
    @discardableResult
    func finish(
        _ chosen: [Finding],
        _ lines: ArraySlice<OperationResult<Item>.Line>,
        _ operation: HistoryOperation.ID?,
        before: Int64
    ) -> Set<String> {
        // By position: the executor resolves paths, so they may differ. What is not in the result was not started.
        var lines = lines
        var done: Set<String> = []
        var summary = Summary(moved: [], total: chosen.count, operation: operation)
        summary.before = before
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
        return done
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
        progress = Progress(step, owners: owners)
        let portion = items.count > 30 ? items.count / 10 : 1
        if waiting.count >= portion || step.completed >= owners.count {
            hide(waiting)
            waiting = []
        }
    }

    /// What another section removed may have been around rows of this one.
    func drop(_ paths: Set<String>) {
        hide(paths)
        save()
    }

    /// Everything inside a removed folder is gone with it.
    private func hide(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        func isGone(_ item: Item) -> Bool { paths.contains { item.path == $0 || item.path.hasPrefix($0 + "/") } }
        for index in findings.indices.reversed() {
            var finding = findings[index]
            // The copy that had to stay went away as an old file. Another one takes its place.
            if let kept = finding.duplicate?.kept, isGone(kept), let next = finding.items.first(where: { !isGone($0) })
            {
                finding = finding.keeping(next)
            }
            finding.items.removeAll(where: isGone)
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
        try? workspace.save(result, of: section.rawValue)
    }
}

extension Finding {
    /// A damaged file may still be valid JSON. Without items or with an impossible size it would stop the app.
    fileprivate var isWhole: Bool { !items.isEmpty && items.allSatisfy { $0.hasPossibleSize } }

    /// The same files and folders would go, unchanged. That also tells which copy stays.
    fileprivate func hasSameObjects(as other: Finding) -> Bool {
        func objects(_ items: [Item]) -> Set<[AnyHashable]> { Set(items.map { [$0.path, $0.identity] }) }
        return objects(items) == objects(other.items)
    }
}

extension Item {
    fileprivate var hasPossibleSize: Bool { [size, guaranteedSize].allSatisfy((0...1 << 50).contains) }
}
