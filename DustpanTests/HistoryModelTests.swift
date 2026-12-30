import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// Runs on the demo files in a temporary folder with a Trash of its own.
private func demoModel() async throws -> HistoryModel {
    let workspace = try DemoData.workspace()
    let model = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
    await model.load()
    await model.fillWithDemo(home: workspace.home)
    return model
}

private func cleanUp(_ model: HistoryModel) async {
    for operation in model.operations { await model.restore(operation.entries, keepingBoth: true) }
    #expect(model.totals.inTrash == 0)
    try? FileManager.default.removeItem(at: model.database.deletingLastPathComponent())
}

@Suite(.serialized) struct HistoryModelTests {
    @Test func `FR-503 undo takes the newest operation and never an older one`() async throws {
        let model = try await demoModel()
        let undo = UndoManager()
        model.undoManager = undo
        #expect(undo.canUndo)
        let newest = try #require(model.lastUndoable)
        #expect(newest.id == model.operations.first?.id)

        await model.restore(newest.entries)
        #expect(model.operations.contains { $0.id != newest.id && $0.status == .canRestore(4) })
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
        await cleanUp(model)
    }

    @Test func `FR-506 a conflict asks and does nothing by itself`() async throws {
        let model = try await demoModel()
        await model.restore(try #require(model.lastUndoable).entries)
        let conflict = try #require(model.conflict)
        #expect(conflict.entries.map(\.name) == ["report.pdf"])
        #expect(conflict.restored == 1 && conflict.total == 2)
        #expect(model.totals.inTrash > 0)
        await cleanUp(model)
        #expect(model.conflict == nil)
    }

    @Test func `FR-501 search by name and path, filter by type`() async throws {
        let model = try await demoModel()
        #expect(model.days.flatMap(\.operations).count == 3)
        model.search = "REPORT"
        #expect(model.days.flatMap(\.operations).count == 1)
        model.search = "web-client"
        #expect(model.days.flatMap(\.operations).count == 1)
        model.search = ""
        model.kind = .file
        #expect(model.days.flatMap(\.operations).count == 2)
        await cleanUp(model)
    }

    @Test func `ERR-007 two loads at launch open the history once`() async throws {
        let workspace = try DemoData.workspace()
        let model = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        async let first: Void = model.load()
        async let second: Void = model.load()
        _ = await (first, second)
        #expect(!model.isUnavailable)
        try? FileManager.default.removeItem(at: workspace.folder)
    }

    @Test func `FR-503 undo stays available after an attempt that failed`() async throws {
        let model = try await demoModel()
        let undo = UndoManager()
        model.undoManager = undo
        // Used while another action runs, so nothing is put back.
        model.isWorking = true
        undo.undo()
        try await Task.sleep(for: .milliseconds(50))
        model.isWorking = false
        #expect(!undo.canUndo)
        await model.load()
        #expect(undo.canUndo)
        await cleanUp(model)
    }

    @Test func `FR-503 a reload keeps undo of typing`() async throws {
        let model = try await demoModel()
        let undo = UndoManager()
        model.undoManager = undo
        let field = NSObject()
        undo.registerUndo(withTarget: field) { _ in }
        undo.setActionName("Typing")
        await model.load()
        #expect(undo.undoActionName == "Typing")
        await cleanUp(model)
    }

    @Test func `ERR-007 the app says when the history does not work and recovers`() async throws {
        let isBroken = Broken()
        let workspace = try DemoData.workspace()
        let model = HistoryModel(database: workspace.database) {
            if isBroken.value { throw CocoaError(.fileReadCorruptFile) }
            return try workspace.makeExecutor()
        }
        await model.load()
        #expect(model.isUnavailable)
        isBroken.value = false
        await model.load()
        #expect(!model.isUnavailable)
        try? FileManager.default.removeItem(at: workspace.folder)
    }
}

nonisolated private final class Broken: @unchecked Sendable { var value = true }

@Test func `SAFE-014 only a debug build with --live changes the disk`() {
    #expect(AppMode.isDryRun(isDebug: true, arguments: ["Dustpan"]))
    #expect(!AppMode.isDryRun(isDebug: true, arguments: ["Dustpan", "--live"]))
    #expect(!AppMode.isDryRun(isDebug: false, arguments: ["Dustpan"]))
}

@Test func `FR-605 every text exists in both languages`() throws {
    let file = URL(filePath: #filePath).appending(path: "../../Dustpan/Localizable.xcstrings").standardized
    let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let strings = try #require(catalog["strings"] as? [String: [String: Any]])
    for (key, value) in strings {
        let languages = (value["localizations"] as? [String: Any])?.keys.sorted()
        #expect(languages == ["en", "uk"], "\(key)")
    }
}

@Test func `FR-605 every reason and problem has a Ukrainian text`() {
    let reasons: [Reason] =
        [
            .projectInactive(days: 5), .notOpened(days: 5), .worktreeInactive(days: 5), .ignoredInWorktree,
            .unusedInDocker, .added(days: 5), .unchanged(days: 5), .installer(app: "x", isCertain: true),
            .installer(app: "x", isCertain: false), .duplicate(of: "/x"), .notLaunched(days: 5), .launchUnknown,
            .leftover(bundleID: "x", app: "/x.app"), .sorted(rule: "x"), .sorted(rule: nil),
        ]
        + Cache.allCases.map(Reason.cache)
    let problems: [Problem] = [
        .protectedPlace, .secretFile, .cloudOnly, .changed, .reasonExpired, .missing, .noPermission, .placeTaken,
        .notInTrash, .interrupted, .system(code: 5, domain: "x"), .containsRepository, .commitMissing,
        .repositoryMissing, .worktreeNotRestored, .git("x"), .leftovers, .inUse, .docker("x"),
        .tagsRemoved(["x"], message: "x"),
    ]
    let blockers: [Blocker] = [
        .changedFiles(2), .hiddenChanges(2), .unpushedCommits(2), .noRemote, .locked, .nestedRepository,
        .unfinishedOperation, .folderMissing, .noLockfile, .trackedByGit, .active(days: 0), .active(days: 3),
        .unknownActivity, .inUse(by: "x"), .cloudOnly, .unreadable,
        .backgroundItem,
    ]
    for var text in reasons.map(\.text) + problems.map(\.text) + problems.map(\.advice) + blockers.map(\.text)
        + blockers.compactMap(\.advice)
    {
        text.locale = Locale(identifier: "uk")
        #expect(String(localized: text).contains { ("а"..."я").contains($0) }, "\(text.key)")
    }
    var days = Reason.projectInactive(days: 2).text
    days.locale = Locale(identifier: "uk")
    #expect(String(localized: days) == "Проєкт не змінювався 2 дні")
}
