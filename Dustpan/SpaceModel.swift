import DustpanModel
import DustpanScan
import Foundation
import Observation

/// The map of the space: what the folders take. Only in memory, and nothing can be removed from it (SPC-001).
@MainActor @Observable
final class SpaceModel {
    enum Row: Identifiable {
        case folder(SpaceMap.Folder)
        /// What lies right in the open folder.
        case files(Int64)

        var id: Int { if case .folder(let folder) = self { folder.id } else { -1 } }
        var size: Int64 {
            switch self {
            case .folder(let folder): folder.size
            case .files(let size): size
            }
        }
    }

    /// Instead of the overview, not a section of its own.
    var isShown = false
    var selected: Row.ID?
    private(set) var map: SpaceMap?
    private(set) var countedAt: Date?
    private(set) var isCounting = false
    private(set) var progress = 0.0
    private(set) var checking: String?
    /// The open folder; `nil` for the list the map starts with.
    private(set) var current: Int?
    private(set) var rows: [Row] = []

    private let workspace: Workspace
    private let scans: [CleaningModel]
    private let sorting: SortingModel
    private let history: HistoryModel
    private var task: Task<Void, Never>?

    /// Never at the same time as a scan or a change on the disk (SPC-006).
    init(_ workspace: Workspace, scans: [CleaningModel], sorting: SortingModel, history: HistoryModel) {
        self.workspace = workspace
        self.scans = scans
        self.sorting = sorting
        self.history = history
        sorting.willScan = { [weak self] in self?.stop() }
        history.willWork = { [weak self] in self?.stop() }
        for scan in scans { scan.willScan = { [weak self] in self?.stop() } }
        var used = workspace.preferences.current
        workspace.preferences.observe { [weak self] new in
            defer { used = new }
            // The map may show a place that must not be looked at any more.
            if used.exclusions != new.exclusions || used.projectFolders != new.projectFolders
                || used.includesCloudDrive != new.includesCloudDrive
            {
                self?.forget()
            }
        }
    }

    var canStart: Bool {
        !isCounting && !scans.contains(where: \.isBusy) && !sorting.isPlanning && !sorting.isSorting
            && !history.isWorking
    }

    /// Only the user starts it.
    func start() {
        guard canStart, workspace.preferences.current.hasAcceptedTerms else { return }
        isCounting = true
        progress = 0
        let scanner = workspace.spaceScanner
        let (steps, continuation) = AsyncStream.makeStream(
            of: (Double, String).self,
            bufferingPolicy: .bufferingNewest(1)
        )
        task = Task {
            let count = Task(priority: .utility) {
                defer { continuation.finish() }
                return try await scanner.scan { continuation.yield(($0, $1)) }
            }
            let map = await withTaskCancellationHandler {
                for await (progress, path) in steps {
                    self.progress = progress
                    checking = path
                }
                return try? await count.value
            } onCancel: {
                count.cancel()
            }
            isCounting = false
            checking = nil
            // A stopped count leaves the last whole one.
            guard !Task.isCancelled, let map else { return }
            self.map = map
            countedAt = .now
            show(nil)
        }
    }

    func stop() { task?.cancel() }

    private func forget() {
        stop()
        map = nil
        countedAt = nil
        show(nil)
    }

    // MARK: Folders

    func canOpen(_ row: Row) -> Bool {
        guard case .folder(let folder) = row else { return false }
        return folder.state == .counted && (!folder.children.isEmpty || folder.filesSize > 0)
    }

    func open(_ id: Row.ID?) {
        guard let row = rows.first(where: { $0.id == id }), canOpen(row) else { return }
        show(row.id)
    }

    /// One folder up, and from the first list back to the overview.
    func goBack() {
        guard let map, let current else {
            isShown = false
            return
        }
        show(map.folders[current].parent)
        selected = current
    }

    private func show(_ id: Int?) {
        current = id
        selected = nil
        guard let map else {
            rows = []
            return
        }
        rows = (id.map { map.folders[$0].children } ?? map.roots).map { .folder(map.folders[$0]) }
        if let id, map.folders[id].filesSize > 0 {
            let files = Row.files(map.folders[id].filesSize)
            rows.insert(files, at: rows.firstIndex { $0.size < files.size } ?? rows.endIndex)
        }
    }

    func path(of id: Row.ID?) -> String? {
        guard let map, let id = id == -1 ? current : id, map.folders.indices.contains(id) else { return nil }
        return map.path(of: id)
    }
}
