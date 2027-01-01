import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// The map on the demo home. It reads, and changes nothing around it.
@MainActor @Suite(.serialized) struct SpaceModelTests {
    private let workspace: Workspace
    private let cleaning: CleaningModel
    private let sorting: SortingModel
    private let history: HistoryModel
    private let space: SpaceModel

    init() throws {
        workspace = try DemoData.start(pause: .zero)
        cleaning = CleaningModel(workspace)
        let workspace = workspace
        sorting = SortingModel(workspace)
        history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        space = SpaceModel(workspace, scans: [cleaning], sorting: sorting, history: history)
    }

    private func wait(while isBusy: () -> Bool) async throws {
        while isBusy() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func change(_ edit: (inout Preferences) -> Void) {
        var preferences = workspace.preferences.current
        edit(&preferences)
        workspace.preferences.publish(preferences)
    }

    private func count() async throws {
        space.start()
        try await wait { space.isCounting }
    }

    @Test func `SPC-001 into a folder, back, and out to the overview`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        space.isShown = true
        try await count()
        #expect(space.rows.count == 2 && space.countedAt != nil && space.current == nil)
        let work = try #require(space.rows.first { space.path(of: $0.id) == workspace.home + "/Work" })
        space.open(work.id)
        #expect(space.path(of: space.current) == workspace.home + "/Work" && !space.rows.isEmpty)
        #expect(space.rows.map(\.size) == space.rows.map(\.size).sorted(by: >))
        space.goBack()
        #expect(space.current == nil && space.selected == work.id && space.isShown)
        space.goBack()
        #expect(!space.isShown)
    }

    @Test func `SPC-001 SPC-007 the map changes no numbers and leaves no files`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        cleaning.scan()
        try await wait { cleaning.isScanning }
        let (size, findings) = (cleaning.removableSize, cleaning.findings)
        let files = try FileManager.default.subpathsOfDirectory(atPath: workspace.folder.path).sorted()
        try await count()
        #expect(space.map != nil)
        #expect(cleaning.removableSize == size && cleaning.findings == findings)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: workspace.folder.path).sorted() == files)
    }

    @Test func `SPC-006 the map and a scan never run together`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        cleaning.scan()
        space.start()
        #expect(!space.isCounting && !space.canStart)
        try await wait { cleaning.isScanning }

        try await count()
        let counted = try #require(space.countedAt)
        space.start()
        #expect(space.isCounting)
        cleaning.scan()
        #expect(cleaning.isScanning)
        try await wait { space.isCounting }
        #expect(space.countedAt == counted && space.map != nil, "A stopped count leaves the last whole one")
        try await wait { cleaning.isScanning }
    }

    @Test func `SPC-006 the map and a change on the disk never run together`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        cleaning.scan()
        try await wait { cleaning.isScanning }

        space.start()
        sorting.plan()
        #expect(!space.canStart)
        try await wait { space.isCounting || sorting.isPlanning }
        #expect(space.map == nil, "The plan stopped it")

        space.start()
        #expect(space.isCounting)
        cleaning.clean(with: history)
        #expect(!space.canStart)
        try await wait { cleaning.isCleaning || space.isCounting }
        #expect(cleaning.summary?.moved.isEmpty == false && space.map == nil, "The cleanup stopped it")
        #expect(space.canStart)

        history.isWorking = true
        space.start()
        #expect(!space.isCounting)
        history.isWorking = false
    }

    @Test func `SPC-004 a new exclusion takes the map away`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        try await count()
        change { $0.exclusions.append(workspace.home + "/Work") }
        #expect(space.map == nil && space.rows.isEmpty && space.countedAt == nil)
        try await count()
        let work = try #require(space.rows.first { space.path(of: $0.id) == workspace.home + "/Work" })
        #expect(!space.canOpen(work))
    }

    @Test func `SPC-007 TERMS-001 nothing is read before the consent`() async throws {
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        change { $0.acceptedTerms = 0 }
        space.start()
        #expect(!space.isCounting)
    }
}
