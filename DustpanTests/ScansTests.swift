import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// Scans of one section and of everything, on the demo home.
@MainActor @Suite(.serialized) struct ScansTests {
    private let workspace: Workspace
    private let development: CleaningModel
    private let files: CleaningModel
    private let apps: CleaningModel
    private let docker: DockerModel
    private let sorting: SortingModel
    private let scans: Scans

    init() throws {
        workspace = try DemoData.start(pause: .zero)
        development = CleaningModel(workspace)
        files = CleaningModel(workspace, section: .files)
        apps = CleaningModel(workspace, section: .apps)
        docker = DockerModel(workspace)
        sorting = SortingModel(workspace)
        scans = Scans(development: development, files: files, apps: apps, docker: docker, sorting: sorting)
    }

    private func wait() async throws {
        while development.isBusy || files.isBusy || apps.isBusy || docker.isBusy || sorting.isPlanning {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func scanAll() async throws {
        scans.all()
        try await wait()
    }

    private func remove() { try? FileManager.default.removeItem(at: workspace.folder) }

    private func saved(_ section: String) throws -> Data { try Data(contentsOf: workspace.saved(section)) }

    @Test func `FR-013 Find works in the open section, and only where there is a list`() async throws {
        defer { remove() }
        #expect(scans.searched(in: .docker) == nil, "No rows yet, so no field either")
        try await scanAll()
        for (section, list) in [
            (AppSection.development, development), (.files, files), (.apps, apps), (.docker, docker),
        ] as [(AppSection, any Searchable)] { #expect(scans.searched(in: section) === list) }
        #expect(scans.searched(in: .overview) == nil && scans.searched(in: .history) == nil)
        sorting.isShown = true
        #expect(scans.searched(in: .files) == nil)
    }

    @Test func `FR-012 one section is scanned alone, and everything together`() async throws {
        defer { remove() }
        try await scanAll()
        #expect(scans.differentDates.isEmpty && scans.oldest != nil)
        let others = (files.scannedAt, apps.scannedAt, docker.scannedAt)
        #expect(others.0 != nil && others.1 != nil && others.2 != nil && sorting.plannedAt != nil)
        let app = try #require(apps.rows.first { $0.canBeRemoved })
        apps.toggle(app)
        docker.toggle(try #require(docker.rows.first))
        let (chosenApps, chosenDocker, result) = (apps.selected, docker.selected, try saved("files"))

        scans.only(.development)
        #expect(development.isScanning && !files.isScanning && !apps.isScanning && !docker.isScanning)
        #expect(!sorting.isPlanning)
        try await wait()
        #expect(others == (files.scannedAt, apps.scannedAt, docker.scannedAt))
        #expect(apps.selected == chosenApps && docker.selected == chosenDocker)
        #expect(try saved("files") == result)

        scans.only(.files)
        #expect(files.isScanning && sorting.isPlanning && !development.isScanning && !apps.isScanning)
        try await wait()
    }

    @Test func `FR-004 a stopped scan gives the earlier result back, also after a restart`() async throws {
        defer { remove() }
        try await scanAll()
        let cache = try #require(development.findings.first { $0.isPreselected })
        development.toggle(cache)
        let (findings, selected, date) = (development.findings, development.selected, development.scannedAt)
        #expect(!selected.contains(cache.id))

        development.scan()
        development.scan()
        #expect(development.findings.isEmpty)
        development.stop()
        try await wait()
        #expect(development.findings == findings && development.selected == selected)
        #expect(development.stopNote != nil)
        #expect(development.scannedAt == date && development.isComplete && development.isEarlierResult)
        let later = CleaningModel(workspace)
        #expect(Set(later.findings) == Set(findings) && later.scannedAt == date && later.isComplete)

        development.scan()
        try await wait()
        #expect(!development.isEarlierResult && development.scannedAt != date && development.stopNote == nil)
    }

    @Test func `FR-004 the first scan keeps what it found when it is stopped`() async throws {
        defer { remove() }
        #expect(development.stopNote == nil)
        development.scan()
        development.stop()
        try await wait()
        #expect(development.scannedAt != nil && !development.isEarlierResult && !development.isComplete)
        #expect(development.stopNote != nil, "The section itself says that the list is not whole")
    }

    @Test func `FR-008 an exclusion added during a stopped scan holds for the earlier result`() async throws {
        defer { remove() }
        try await scanAll()
        let finding = try #require(development.findings.first { $0.kind == .nodeModules })
        development.scan()
        development.preferences.exclusions.append(finding.items[0].path)
        development.stop()
        try await wait()
        #expect(!development.findings.isEmpty && !development.findings.contains { $0.id == finding.id })
        #expect(!CleaningModel(workspace).findings.contains { $0.id == finding.id })
    }

    @Test func `FR-012 rows that stayed the same keep their marks, others lose them`() async throws {
        defer { remove() }
        try await scanAll()
        files.group = .oldFiles
        let rows = files.rows.filter { $0.canBeRemoved && $0.kind == .file && $0.duplicate == nil }
        try #require(rows.count >= 4)
        for row in rows[0..<3] where !files.selected.contains(row.id) { files.toggle(row) }
        let (same, changed, gone, other) = (rows[0], rows[1], rows[2], rows[3])
        #expect(files.selected == [same.id, changed.id, gone.id])
        // Another file with the same name, size and age.
        let attributes = try FileManager.default.attributesOfItem(atPath: changed.id)
        let data = try Data(contentsOf: URL(filePath: changed.id))
        try FileManager.default.removeItem(atPath: changed.id)
        try data.write(to: URL(filePath: changed.id))
        try FileManager.default.setAttributes(
            [
                .modificationDate: try #require(attributes[.modificationDate]),
                .creationDate: try #require(attributes[.creationDate]),
            ],
            ofItemAtPath: changed.id
        )
        try FileManager.default.removeItem(atPath: gone.id)

        scans.only(.files)
        try await wait()
        #expect(files.findings.contains { $0.id == changed.id } && !files.findings.contains { $0.id == gone.id })
        #expect(files.selected == [same.id])
        #expect(!files.selected.contains(other.id))
    }

    @Test func `FR-012 a scan keeps the copy the user chose to keep`() async throws {
        defer { remove() }
        try await scanAll()
        files.group = .duplicates
        let group = try #require(files.rows.first { $0.duplicate != nil && $0.canBeRemoved })
        let chosen = try #require(group.items.first)
        files.keep(chosen, in: group)
        if !files.selected.contains(group.id) { files.toggle(group) }
        scans.only(.files)
        try await wait()
        let later = try #require(files.findings.first { $0.id == group.id })
        #expect(later.duplicate?.kept.path == chosen.path && !later.items.contains { $0.path == chosen.path })
        #expect(files.selected.contains(group.id))
    }

    @Test func `FR-431 leftovers lose their mark together with the app`() async throws {
        defer { remove() }
        try await scanAll()
        let leftover = try #require(apps.findings.first { $0.owner != nil && $0.canBeRemoved })
        let app = try #require(leftover.owner)
        apps.toggle(leftover)
        #expect(apps.selected.isSuperset(of: [leftover.id, app]))
        scans.only(.apps)
        try await wait()
        #expect(apps.selected.isSuperset(of: [leftover.id, app]))
        // An update of the app.
        try Data("new".utf8).write(to: URL(filePath: app + "/added"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now - 300 * 86_400],
            ofItemAtPath: app
        )
        scans.only(.apps)
        try await wait()
        #expect(!apps.selected.contains(app) && !apps.selected.contains(leftover.id))
    }

    @Test func `FR-600 the overview tells when the dates differ`() async throws {
        defer { remove() }
        try await scanAll()
        // The file of an earlier day, as the app finds it after a launch.
        let result = try JSONSerialization.jsonObject(with: saved("apps"))
        var old = try #require(result as? [String: Any])
        old["scannedAt"] = (Date.now - 86_400).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: old).write(to: workspace.saved("apps"))
        let later = Scans(
            development: development,
            files: files,
            apps: CleaningModel(workspace, section: .apps),
            docker: docker,
            sorting: sorting
        )
        #expect(Set(later.differentDates.keys) == [.development, .files, .apps, .docker])
        #expect(later.oldest == later.differentDates[.apps])
    }

    @Test func `FR-306 a change of the apps makes installers doubtful until Files is scanned`() async throws {
        defer { remove() }
        try await scanAll()
        #expect(
            !files.isAppListOld && files.findings.contains { if case .installer = $0.reason { true } else { false } }
        )
        let app = try #require(apps.rows.first { $0.canBeRemoved && $0.owner == nil })
        try FileManager.default.removeItem(atPath: app.id)
        scans.only(.apps)
        try await wait()
        files.checkAppList()
        #expect(files.isAppListOld && CleaningModel(workspace, section: .files).isAppListOld)
        scans.only(.files)
        try await wait()
        #expect(!files.isAppListOld)
    }

    @Test func `FR-012 an action on old data checks every item again`() async throws {
        defer { remove() }
        try await scanAll()
        files.group = .oldFiles
        let row = try #require(files.rows.first { $0.canBeRemoved && $0.kind == .file })
        files.scan()
        try Data("changed meanwhile".utf8).write(to: URL(filePath: row.id))
        files.stop()
        try await wait()
        #expect(files.isEarlierResult)
        if !files.selected.contains(row.id) { files.toggle(row) }
        let history = HistoryModel(database: workspace.database) { [workspace] in try workspace.makeExecutor() }
        files.clean(with: history)
        try await wait()
        #expect(files.summary?.moved.isEmpty == true && files.failures[row.id] != nil)
        #expect(FileManager.default.fileExists(atPath: row.id))
    }

    /// Written by the version before scans of one section.
    @Test func `FR-009 results of the earlier version are read, and damaged ones are left out`() throws {
        defer { remove() }
        let path = workspace.home + "/Downloads/data/dataset-export.csv"
        func finding(_ items: String) -> String {
            #"{"name":"dataset-export.csv","id":"\#(path)","hasLocalDeploy":false,"blockers":[],"items":[\#(items)]}"#
        }
        func item(size: String) -> String {
            """
            {"size":\(size),"path":"\(path)","identity":{"volumeID":16777234,"size":12501135,"fileID":154329806,
            "modifiedAt":810262560.266114},"guaranteedSize":12505088,"kind":"file","reason":{"unchanged":{"days":118}}}
            """
        }
        func load(_ findings: String) throws -> CleaningModel {
            let text = #"{"findings":[\#(findings)],"unreadable":[],"scannedAt":820457761.299454,"isComplete":true}"#
            try Data(text.utf8).write(to: workspace.saved("files"))
            return CleaningModel(workspace, section: .files)
        }
        let good = try load(finding(item(size: "12505088")))
        #expect(
            good.findings.map(\.id) == [path]
                && good.scannedAt == Date(timeIntervalSinceReferenceDate: 820457761.299454)
        )

        #expect(try load(finding("")).findings.isEmpty, "Nothing in it")
        #expect(try load(finding(item(size: "-1"))).findings.isEmpty)
        let huge = finding(item(size: "9223372036854775807"))
        #expect(try load(huge + "," + huge).removableSize == 0)
        for text in ["", "{", "[]", #"{"findings":[{}]}"#] {
            try Data(text.utf8).write(to: workspace.saved("files"))
            try Data(text.utf8).write(to: workspace.saved("docker"))
            #expect(CleaningModel(workspace, section: .files).scannedAt == nil)
            #expect(DockerModel(workspace).content == nil)
        }
        let docker = """
            {"scannedAt":820457761.806512,"content":{"context":"demo","items":[{"id":"sha256:a0","guaranteedSize":SIZE,
            "digests":[],"size":SIZE,"name":"","createdAt":808361760,"isBuiltHere":false,"isAnonymous":false,
            "kind":"image","isInUse":false,"tags":[]}]}}
            """
        for (size, isRead) in [("1200000000", true), ("9223372036854775807", false)] {
            let text = docker.replacing("SIZE", with: size)
            try Data(text.utf8).write(to: workspace.saved("docker"))
            #expect((DockerModel(workspace).content != nil) == isRead)
        }
    }
}
