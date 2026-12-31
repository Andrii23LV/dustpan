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
        try fixture.move("Downloads/b.pdf", to: "Downloads/Docs/Finance/2026"),
    ]
    let executor = try fixture.executor()
    #expect(try await executor.sort(moves).lines.map(\.outcome) == [.done, .done])
    #expect(
        fixture.text("Downloads/images/a.png") == "text" && fixture.text("Downloads/Docs/Finance/2026/b.pdf") == "text"
    )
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
    let move = try fixture.move("Downloads/a.pdf", to: "Downloads/Docs")
    _ = try fixture.item("Downloads/Docs/a.pdf", text: "mine")
    // Another file appears right before the move.
    let appearing = FolderTrash(fixture.trash) { [home = fixture.home] _ in
        let path = home + "/Downloads/Docs/a 2.pdf"
        guard !FileManager.default.fileExists(atPath: path) else { return }
        try "just now".write(toFile: path, atomically: false, encoding: .utf8)
    }
    let executor = try fixture.executor(appearing)
    #expect(try await executor.sort([move]).doneCount == 1)
    #expect(fixture.text("Downloads/Docs/a.pdf") == "mine")
    #expect(fixture.text("Downloads/Docs/a 2.pdf") == "just now")
    #expect(fixture.text("Downloads/Docs/a 3.pdf") == "text")
    let entry = try await executor.history()[0].entries[0]
    #expect(entry.resultPath == fixture.home + "/Downloads/Docs/a 3.pdf")
    #expect(try await executor.restore([entry]).doneCount == 1)
}

@Test func `SAFE-004 SAFE-005 FR-328 files that must stay are skipped, the rest is sorted`() async throws {
    let fixture = try Fixture()
    let changed = try fixture.move("Downloads/changed.pdf", to: "Downloads/Docs")
    try Data("other text".utf8).write(to: URL(filePath: changed.item.path))
    let protected = try fixture.move("Downloads/p.pdf", to: ".ssh")
    let excluded = try fixture.move("Downloads/e.pdf", to: "Downloads/Docs/keep")
    let unfinished = try fixture.move("Downloads/u.pdf.crdownload", to: "Downloads/Docs")
    let secret = try fixture.move("Downloads/s.pem", to: "Downloads/Docs")
    var fresh = try fixture.move("Downloads/f.pdf", to: "Downloads/Docs")
    _ = try fixture.item("Downloads/f.pdf")
    fresh.item.identity = try FileStatus(path: fresh.item.path).identity
    let good = try fixture.move("Downloads/good.pdf", to: "Downloads/Docs")
    let executor = try fixture.executor(FolderTrash(fixture.trash), exclusions: [fixture.home + "/Downloads/Docs/keep"])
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
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Downloads/Docs")])
    // The way most apps save: a new file takes the place of the old one.
    try Fixture.save("edited", at: fixture.home + "/Downloads/Docs/a.txt")
    let operation = try await executor.history()[0]
    #expect(operation.status == .canRestore(1))
    #expect(try await executor.restore(operation.entries).doneCount == 1)
    #expect(fixture.text("Downloads/a.txt") == "edited")
    #expect(try await executor.history()[1].status == .restored(1, of: 1))
}

@Test func `FR-329 another file with the name of a sorted one is not touched`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Downloads/Docs")])
    try FileManager.default.removeItem(atPath: fixture.home + "/Downloads/Docs/a.txt")
    try await Task.sleep(for: .milliseconds(20))
    _ = try fixture.item("Downloads/Docs/a.txt", text: "another")
    let operation = try await executor.history()[0]
    #expect(operation.entries[0].state == .gone)
    #expect(try await executor.restore(operation.entries).lines.isEmpty)
    #expect(fixture.text("Downloads/Docs/a.txt") == "another")
}

@Test func `SAFE-003 a crash while a saved document goes back is settled`() async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.txt", to: "Downloads/Docs")
    await #expect(processExitsWith: .signal(SIGKILL)) {
        [root = fixture.root as String, path = move.item.path as String] in
        let trash = root + "/home/.Trash"
        do {
            let executor = try Fixture.executor(root: root, FolderTrash(trash))
            _ = try await executor.sort([Fixture.sortMove(path, to: root + "/home/Downloads/Docs")])
        }
        try Fixture.save("edited", at: root + "/home/Downloads/Docs/a.txt")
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
    _ = try await executor.sort([try fixture.move("Downloads/a.txt", to: "Downloads/Docs")])
    try FileManager.default.removeItem(atPath: fixture.home + "/Downloads/Docs/a.txt")
    #expect(try await executor.history()[0].entries[0].state == .gone)
}

/// In older versions a rule could lead out of Downloads, even into the home folder. Such a history stays usable.
@Test(arguments: ["", "Documents/Finance"], [nil, CrashPoint.beforeMove, .afterMove])
func `SAFE-003 FR-329 what an older version sorted elsewhere goes back`(folder: String, crash: CrashPoint?) async throws
{
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.png", to: folder)
    let destination = move.folder + "/a.png"
    try FileManager.default.createDirectory(atPath: move.folder, withIntermediateDirectories: true)
    do {
        let journal = try Journal(path: fixture.database)
        let entry = try journal.addIntent(
            move.item,
            linkCount: 1,
            resultPath: destination,
            operation: journal.addOperation(.sort, at: .now),
            volumeUUID: FileLocator(volumeOf: fixture.home).volumeUUID,
            at: .now
        )
        if crash != .beforeMove { #expect(rename(move.item.path, destination) == 0) }
        if crash == nil {
            try journal.update(entry, state: .done, fileID: move.item.identity.fileID, at: .now)
        }
    }
    let executor = try fixture.executor()
    let operation = try await executor.history()[0]
    #expect(operation.status == (crash == .beforeMove ? .nothingDone : .canRestore(1)))
    if crash != .beforeMove {
        #expect(try await executor.restore(operation.entries).doneCount == 1)
        #expect(try await executor.history()[1].status == .restored(1, of: 1))
    }
    #expect(fixture.text("Downloads/a.png") == "text")
}

@Test func `FR-320 FR-325 files are sorted only from Downloads and only inside it`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    for folder in ["Documents", "Desktop/x", "Work/app/src", "", "Downloads", "Downloads/../Documents"] {
        let result = try await executor.sort([try fixture.move("Downloads/a.pdf", to: folder)])
        #expect(result.lines.map(\.outcome) == [.skipped(.protectedPlace)], "\(folder)")
        #expect(fixture.text("Downloads/a.pdf") == "text")
    }
    for path in ["Documents/b.pdf", "Downloads/deep/b.pdf"] {
        let result = try await executor.sort([try fixture.move(path, to: "Downloads/Docs")])
        #expect(result.lines.map(\.outcome) == [.skipped(.protectedPlace)], "\(path)")
        #expect(fixture.text(path) == "text")
    }
}

@Test func `SAFE-021 a folder swapped right before sorting does not redirect the file`() async throws {
    let fixture = try Fixture()
    let move = try fixture.move("Downloads/a.pdf", to: "Downloads/Docs")
    _ = try fixture.item(".ssh/config")
    let swap = FolderTrash(fixture.trash) { [home = fixture.home] _ in
        #expect(rmdir(home + "/Downloads/Docs") == 0)
        #expect(symlink(home + "/.ssh", home + "/Downloads/Docs") == 0)
    }
    let result = try await fixture.executor(swap).sort([move])
    #expect(result.lines.map(\.outcome) == [.failed(.changed)])
    #expect(fixture.text(".ssh/a.pdf") == nil && fixture.text("Downloads/a.pdf") == "text")
}

@Test func `SAFE-020 a sorted file goes back only to Downloads`() async throws {
    let fixture = try Fixture()
    do { _ = try await fixture.executor().sort([try fixture.move("Downloads/a.txt", to: "Downloads/Docs")]) }
    try fixture.changeHistory("source_path='\(fixture.home)/Work/app/a.txt'")
    let executor = try fixture.executor()
    let result = try await executor.restore(executor.history().flatMap(\.entries))
    #expect(result.lines.map(\.outcome) == [.skipped(.protectedPlace)])
    #expect(fixture.text("Work/app/a.txt") == nil && fixture.text("Downloads/Docs/a.txt") == "text")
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
