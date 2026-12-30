import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

extension Fixture {
    /// A file that nobody has touched for a while.
    private static func age(_ path: String) throws {
        let old = Date.now - 86_400
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: path)
    }

    fileprivate func move(_ path: String, to folder: String, text: String = "text") throws -> SortMove {
        var item = try item(path, text: text)
        try Self.age(item.path)
        item = try Self.describe(item.path)
        item.reason = .sorted(rule: nil)
        return SortMove(item: item, folder: folder.isEmpty ? home : home + "/" + folder, name: item.name)
    }

    /// A new file takes the place of the old one and its creation date.
    static func save(_ text: String, at path: String) throws {
        try Data(text.utf8).write(to: URL(filePath: path + ".new"))
        _ = try FileManager.default.replaceItemAt(URL(filePath: path), withItemAt: URL(filePath: path + ".new"))
    }

    static func sortMove(_ path: String, to folder: String) throws -> SortMove {
        var item = try describe(path)
        item.reason = .sorted(rule: nil)
        return SortMove(item: item, folder: folder, name: item.name)
    }
}

@Test func `FR-329 sorted files go back like deleted ones`() async throws {
    let fixture = try Fixture()
    let moves = [
        try fixture.move("Downloads/a.png", to: "Downloads/images"),
        try fixture.move("Downloads/b.pdf", to: "Documents/Finance/2026"),
    ]
    let executor = try fixture.executor()
    #expect(try await executor.sort(moves).lines.map(\.outcome) == [.done, .done])
    #expect(fixture.text("Downloads/images/a.png") == "text" && fixture.text("Documents/Finance/2026/b.pdf") == "text")
    let operation = try await executor.history()[0]
    #expect(operation.kind == .sort && operation.status == .canRestore(2))
    let totals = HistoryTotals([operation])
    #expect(totals.freed == 0 && totals.inTrash == 0, "Sorting frees nothing")
    #expect(try await executor.restore(operation.entries).doneCount == 2)
    #expect(fixture.text("Downloads/a.png") == "text" && fixture.text("Downloads/b.pdf") == "text")
    #expect(try await executor.history()[1].status == .restored(2, of: 2))
}

@Test func `FR-329 a sorted file that was renamed still goes back, one that was moved on stays`() async throws {
    let fixture = try Fixture()
    let moves = [
        try fixture.move("Downloads/a.png", to: "Downloads/images"),
        try fixture.move("Downloads/b.png", to: "Downloads/images"),
    ]
    let executor = try fixture.executor()
    _ = try await executor.sort(moves)
    #expect(rename(fixture.home + "/Downloads/images/a.png", fixture.home + "/Downloads/images/new.png") == 0)
    #expect(rename(fixture.home + "/Downloads/images/b.png", fixture.home + "/moved.png") == 0)
    let operation = try await executor.history()[0]
    #expect(operation.entries.map(\.state) == [.done, .restored])
    #expect(try await executor.restore(operation.entries).doneCount == 1)
    #expect(fixture.text("Downloads/a.png") == "text" && fixture.text("moved.png") == "text")
}

@Test func `FR-327 SAFE-017 a taken name gets a number, nothing is overwritten`() async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.pdf", to: "Documents")
    _ = try fixture.item("Documents/a.pdf", text: "mine")
    // Another file appears right before the move.
    let appearing = FolderTrash(fixture.trash) { [home = fixture.home] _ in
        let path = home + "/Documents/a 2.pdf"
        guard !FileManager.default.fileExists(atPath: path) else { return }
        try "just now".write(toFile: path, atomically: false, encoding: .utf8)
    }
    let executor = try fixture.executor(appearing)
    #expect(try await executor.sort([move]).doneCount == 1)
    #expect(fixture.text("Documents/a.pdf") == "mine")
    #expect(fixture.text("Documents/a 2.pdf") == "just now")
    #expect(fixture.text("Documents/a 3.pdf") == "text")
    let entry = try await executor.history()[0].entries[0]
    #expect(entry.resultPath == fixture.home + "/Documents/a 3.pdf")
    #expect(try await executor.restore([entry]).doneCount == 1)
}

@Test func `SAFE-004 SAFE-005 FR-328 files that must stay are skipped, the rest is sorted`() async throws {
    let fixture = try Fixture()
    let changed = try fixture.move("Downloads/changed.pdf", to: "Documents")
    try Data("other text".utf8).write(to: URL(filePath: changed.item.path))
    let protected = try fixture.move("Downloads/p.pdf", to: ".ssh")
    let excluded = try fixture.move("Downloads/e.pdf", to: "Documents/keep")
    let unfinished = try fixture.move("Downloads/u.pdf.crdownload", to: "Documents")
    let secret = try fixture.move("Downloads/s.pem", to: "Documents")
    var fresh = try fixture.move("Downloads/f.pdf", to: "Documents")
    _ = try fixture.item("Downloads/f.pdf")
    fresh.item.identity = try FileStatus(path: fresh.item.path).identity
    let good = try fixture.move("Downloads/good.pdf", to: "Documents")
    let executor = try fixture.executor(FolderTrash(fixture.trash), exclusions: [fixture.home + "/Documents/keep"])
    let result = try await executor.sort([changed, protected, excluded, unfinished, secret, fresh, good])
    #expect(
        result.lines.map(\.outcome) == [
            .skipped(.changed), .skipped(.protectedPlace), .skipped(.protectedPlace), .skipped(.reasonExpired),
            .skipped(.reasonExpired), .skipped(.reasonExpired), .done,
        ]
    )
    #expect(!FileManager.default.fileExists(atPath: fixture.home + "/.ssh"))
}

@Test func `SAFE-014 a dry run sorts nothing and makes no folders`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor(DryRunMutator())
    let result = try await executor.sort([try fixture.move("Downloads/a.png", to: "Downloads/images")])
    #expect(result.lines.map(\.outcome) == [.shown])
    #expect(fixture.text("Downloads/a.png") == "text")
    #expect(!FileManager.default.fileExists(atPath: fixture.home + "/Downloads/images"))
}

@Test(arguments: CrashPoint.allCases)
func `SAFE-003 a crash while sorting is settled at the next launch`(point: CrashPoint) async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.png", to: "Downloads/images")
    let folder = move.folder
    await #expect(processExitsWith: .signal(SIGKILL)) {
        [root = fixture.root as String, path = move.item.path as String, folder = folder as String, point] in
        let crash: @Sendable (String) -> Void = { _ in
            kill(getpid(), SIGKILL)
            while true { pause() }
        }
        let trash = root + "/home/.Trash"
        let mutator = point == .beforeMove ? FolderTrash(trash, before: crash) : FolderTrash(trash, after: crash)
        _ = try await Fixture.executor(root: root, mutator).sort([Fixture.sortMove(path, to: folder)])
    }
    let executor = try fixture.executor()
    let operation = try await executor.history()[0]
    #expect(operation.status == (point == .beforeMove ? .nothingDone : .canRestore(1)))
    if point == .afterMove { #expect(try await executor.restore(operation.entries).doneCount == 1) }
    #expect(fixture.text("Downloads/a.png") == "text")
}

@Test func `FR-329 a sorted document that was saved as a new file still goes back`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Documents")])
    // The way most apps save: a new file takes the place of the old one.
    try Fixture.save("edited", at: fixture.home + "/Documents/a.txt")
    let operation = try await executor.history()[0]
    #expect(operation.status == .canRestore(1))
    #expect(try await executor.restore(operation.entries).doneCount == 1)
    #expect(fixture.text("Downloads/a.txt") == "edited")
    #expect(try await executor.history()[1].status == .restored(1, of: 1))
}

@Test func `FR-329 another file with the name of a sorted one is not touched`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Documents")])
    try FileManager.default.removeItem(atPath: fixture.home + "/Documents/a.txt")
    try await Task.sleep(for: .milliseconds(20))
    _ = try fixture.item("Documents/a.txt", text: "another")
    let operation = try await executor.history()[0]
    #expect(operation.entries[0].state == .gone)
    #expect(try await executor.restore(operation.entries).lines.isEmpty)
    #expect(fixture.text("Documents/a.txt") == "another")
}

@Test func `SAFE-003 a crash while a saved document goes back is settled`() async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.txt", to: "Documents")
    await #expect(processExitsWith: .signal(SIGKILL)) {
        [root = fixture.root as String, path = move.item.path as String] in
        let trash = root + "/home/.Trash"
        do {
            let executor = try Fixture.executor(root: root, FolderTrash(trash))
            _ = try await executor.sort([Fixture.sortMove(path, to: root + "/home/Documents")])
        }
        try Fixture.save("edited", at: root + "/home/Documents/a.txt")
        let crashing = FolderTrash(
            trash,
            after: { _ in
                kill(getpid(), SIGKILL)
                while true { pause() }
            }
        )
        let executor = try Fixture.executor(root: root, crashing)
        _ = try await executor.restore(try await executor.history()[0].entries)
    }
    let executor = try fixture.executor()
    #expect(try await executor.history()[1].status == .restored(1, of: 1))
    #expect(fixture.text("Downloads/a.txt") == "edited")
}

@Test func `FR-329 a sorted file that is gone is reported as gone`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Documents")])
    try FileManager.default.removeItem(atPath: fixture.home + "/Documents/a.txt")
    #expect(try await executor.history()[0].entries[0].state == .gone)
}

@Test(arguments: CrashPoint.allCases)
func `SAFE-003 a crash is settled right when the rule sorts into the home folder`(point: CrashPoint) async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.png", to: "")
    await #expect(processExitsWith: .signal(SIGKILL)) {
        [root = fixture.root as String, path = move.item.path as String, point] in
        let crash: @Sendable (String) -> Void = { _ in
            kill(getpid(), SIGKILL)
            while true { pause() }
        }
        let trash = root + "/home/.Trash"
        let mutator = point == .beforeMove ? FolderTrash(trash, before: crash) : FolderTrash(trash, after: crash)
        _ = try await Fixture.executor(root: root, mutator).sort([Fixture.sortMove(path, to: root + "/home")])
    }
    let executor = try fixture.executor()
    let operation = try await executor.history()[0]
    #expect(operation.status == (point == .beforeMove ? .nothingDone : .canRestore(1)))
    if point == .afterMove { #expect(try await executor.restore(operation.entries).doneCount == 1) }
    #expect(fixture.text("Downloads/a.png") == "text")
    if point == .afterMove { #expect(try await executor.history()[1].status == .restored(1, of: 1)) }
}

@Test func `FR-404 FR-431 an app goes to the Trash and its leftovers follow`() async throws {
    let fixture = try Fixture()
    let app = fixture.home + "/Applications/Tool.app"
    _ = try fixture.item("Applications/Tool.app/Contents/MacOS/run")
    _ = try fixture.item("Library/Caches/com.example.tool/a")
    _ = try fixture.item("Library/Group Containers/com.example.tool/a")
    let cache = fixture.home + "/Library/Caches/com.example.tool"
    let items = [
        try Fixture.describe(app, kind: .app), try Fixture.describe(cache, kind: .folder),
        try Fixture.describe(fixture.home + "/Library/Group Containers/com.example.tool", kind: .folder),
    ]
    let executor = try fixture.executor()
    let result = try await executor.trash(items)
    #expect(result.lines.map(\.outcome) == [.done, .done, .skipped(.protectedPlace)])
    #expect(try await executor.restore(try await executor.history()[0].entries).doneCount == 2)
    #expect(fixture.text("Library/Caches/com.example.tool/a") == "text")
}
