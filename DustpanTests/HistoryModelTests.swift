import DustpanExecution
import DustpanModel
import Foundation
import Observation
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

    @Test func `PRV-010 PRV-040 what is in the Trash can be seen before it goes back`() async throws {
        let model = try await demoModel()
        #expect(model.shownRows.isEmpty, "Closed operations show no files")
        model.expanded = Set(model.operations.map(\.id))
        #expect(model.shownRows.map(\.kind).count { $0 == .file } == 3 && model.shownRows.count == 7)
        let entry = try #require(model.shownRows.first { $0.name == "screen.mov" })
        model.preview(entry)
        let finding = try #require(model.previewed?.finding)
        #expect(finding.items[0].path == entry.trashPath && finding.title == "screen.mov")
        #expect(entry.state == .done && FileManager.default.fileExists(atPath: finding.items[0].path))
        // The arrows go through the files on the screen, and the search takes the rest away.
        model.moveFocus(by: 1)
        #expect(model.previewed != nil && model.previewed?.id != entry.id)
        model.search = "screen"
        #expect(model.previewed == nil)
        model.search = ""
        await cleanUp(model)
    }

    @Test func `FR-509 SAFE-024 erasing takes the history and the saved results, and only the owner reads them`()
        async throws
    {
        let workspace = try DemoData.start(pause: .zero)
        let model = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        await model.load()
        await model.fillWithDemo(home: workspace.home)
        let cleaning = CleaningModel(workspace, section: .files)
        let docker = DockerModel(workspace)
        cleaning.scan()
        await model.erase([cleaning], docker)
        #expect(!model.operations.isEmpty, "Not during a scan: it would write its result later")
        while cleaning.isScanning { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!cleaning.findings.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: workspace.folder.path)
        #expect(files.contains("last-files.json"))
        for path in files.map({ workspace.folder.path + "/" + $0 }) + [workspace.folder.path] {
            let rights = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(try #require(rights) & 0o077 == 0, "\(path)")
        }
        let trash = try FileManager.default.contentsOfDirectory(atPath: workspace.trashFolders[0])
        // Nothing else may start meanwhile, and the settings measure the files again when it ends.
        await confirmation { started in
            withObservationTracking {
                _ = model.isWorking
            } onChange: {
                started()
            }
            await model.erase([cleaning], docker)
        }
        #expect(!model.isWorking)
        #expect(model.operations.isEmpty && !model.isUnavailable && model.lastUndoable == nil)
        #expect(cleaning.findings.isEmpty && cleaning.scannedAt == nil)
        // This used to write everything again.
        cleaning.preferences.exclusions.append(workspace.home + "/Downloads/data")
        #expect(!FileManager.default.fileExists(atPath: workspace.saved("files").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.trashFolders[0]) == trash)
        await cleanUp(model)
    }

    @Test func `PRV-040 a folder in the Trash is not measured again when Finder opens it`() async throws {
        let model = try await demoModel()
        model.expanded = Set(model.operations.map(\.id))
        let entry = try #require(model.shownRows.first { $0.kind == .nodeModules })
        let before = try #require(entry.finding)
        try Data().write(to: URL(filePath: before.items[0].path + "/.DS_Store"))
        let after = try #require(entry.finding)
        #expect(before.items != after.items && before.lookID(isInTrash: true) == after.lookID(isInTrash: true))
        await cleanUp(model)
    }

    @Test func `PRV-SAFE-010 the preview closes before a file goes back`() async throws {
        let model = try await demoModel()
        model.expanded = Set(model.operations.map(\.id))
        let entry = try #require(model.shownRows.first { $0.name == "notes.txt" })
        model.preview(entry)
        await model.restore([entry])
        #expect(!model.isPreviewing && !model.shownRows.contains { $0.id == entry.id })
        model.isWorking = true
        model.preview(model.shownRows[0])
        #expect(!model.isPreviewing, "Not while files move")
        model.isWorking = false
        await cleanUp(model)
    }

    @Test func `PRV-041 a file that left the Trash or was replaced there is not shown`() async throws {
        let model = try await demoModel()
        model.expanded = Set(model.operations.map(\.id))
        let entry = try #require(model.shownRows.first { $0.name == "notes.txt" })
        let path = try #require(entry.trashPath)
        try FileManager.default.moveItem(atPath: path, toPath: path + ".old")
        try Data("another file".utf8).write(to: URL(filePath: path))
        let state = PreviewState(try #require(entry.finding), isLarge: true)
        await state.load(scale: 2)
        #expect(state.content == .unavailable(.changed))
        for name in [path, path + ".old"] { try FileManager.default.removeItem(atPath: name) }
        let next = PreviewState(try #require(entry.finding), isLarge: true)
        await next.load(scale: 2)
        #expect(next.content == .unavailable(.missing))
        model.preview(entry)
        await model.load()
        #expect(!model.hasPreview && !model.shownRows.contains { $0.id == entry.id })
        #expect(model.operations.flatMap(\.entries).first { $0.id == entry.id }?.state == .gone)
        await cleanUp(model)
    }

    @Test func `FR-513 the line about freed space follows the period and the erased history`() async throws {
        let model = try await demoModel()
        #expect(model.freed(keepingDays: 180) == nil, "All of it is still in the Trash")
        model.expanded = Set(model.operations.map(\.id))
        let entry = try #require(model.shownRows.first { $0.name == "notes.txt" })
        try FileManager.default.removeItem(atPath: try #require(entry.trashPath))
        await model.load()
        let size = entry.guaranteedSize
        #expect(size > 0)
        for (keepingDays, days) in [(180, 90), (0, 90), (90, 90), (30, 30)] {
            let freed = try #require(model.freed(keepingDays: keepingDays))
            #expect(freed.days == days && freed.size == size)
        }
        let later = Date.now + 40 * 86_400
        #expect(model.freed(keepingDays: 30, now: later) == nil && model.freed(keepingDays: 180, now: later) != nil)
        #expect(model.freed(keepingDays: 0, now: later + 60 * 86_400) == nil)

        for operation in model.operations { await model.restore(operation.entries, keepingBoth: true) }
        #expect(model.freed(keepingDays: 180) != nil)
        let workspace = try DemoData.workspace()
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        await model.erase([], DockerModel(workspace))
        #expect(model.operations.isEmpty && model.freed(keepingDays: 180) == nil)
        try? FileManager.default.removeItem(at: model.database.deletingLastPathComponent())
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
        .unfinishedOperation, .folderMissing, .ownPrograms, .noLockfile, .trackedByGit, .active(days: 0),
        .active(days: 3),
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

@Test func `SAFE-012 a copied command is safe to paste`() throws {
    #expect("visual-studio-code@1.2".shellQuoted == "visual-studio-code@1.2")
    #expect("localhost:5000/a_b@sha256:0f".shellQuoted == "localhost:5000/a_b@sha256:0f")
    for name in ["a; touch x", "$(id)", "it's `id`", "", "~", "é"] {
        let shell = Process()
        let pipe = Pipe()
        shell.executableURL = URL(filePath: "/bin/zsh")
        shell.arguments = ["-fc", "printf %s " + (try #require(name.shellQuoted))]
        shell.standardOutput = pipe
        try shell.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        #expect(String(decoding: output, as: UTF8.self) == name)
    }
}

/// A terminal takes control characters for keys before the shell sees the quotes.
@Test(arguments: ["a\u{15}touch x\nb", "a\nb", "a\u{1b}[201~", "a\u{202e}b"])
func `SAFE-012 a name with hidden characters gets no command to copy`(name: String) {
    #expect(name.shellQuoted == nil)
}
