import Darwin
import DustpanModel
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

@Test func `FR-502 one item or the whole operation can be put back`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash(try ["a", "b", "c"].map { try fixture.item("Downloads/\($0).txt", text: $0) })
    let entries = try await executor.history()[0].entries

    #expect(try await executor.restore([entries[1]]).doneCount == 1)
    #expect(fixture.text("Downloads/b.txt") == "b")
    #expect(fixture.text("Downloads/a.txt") == nil)
    #expect(try await executor.history()[1].status == .canRestore(2))

    #expect(try await executor.restore(entries).doneCount == 2, "The item that is already back is left alone")
    #expect(fixture.text("Downloads/a.txt") == "a")
    #expect(fixture.text("Downloads/c.txt") == "c")
    #expect(fixture.trashed.isEmpty)
    #expect(try await executor.history().last?.status == .restored(3, of: 3))
}

@Test func `FR-504 putting back is an operation of its own and cannot be repeated`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    let entries = try await executor.history()[0].entries
    _ = try await executor.restore(entries)
    let history = try await executor.history()
    #expect(history.map(\.kind) == [.restore, .trash])
    #expect(history[0].undoOf == history[1].id)
    #expect(history[0].status == .irreversible)
    #expect(history[0].entries[0].name == "a.txt", "Not the name inside the Trash")
    #expect(try await executor.restore(entries).lines.isEmpty)
    #expect(try await executor.history().count == 2)
}

@Test func `FR-505 ERR-006 an emptied Trash is noticed`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    let stale = try await executor.history()[0].entries
    #expect(unlink(fixture.trash + "/" + fixture.trashed[0]) == 0)

    let result = try await executor.restore(stale)
    #expect(result.lines.map(\.outcome) == [.skipped(.notInTrash)])
    let operation = try #require(try await executor.history().last)
    #expect(operation.status == .gone)
    #expect(HistoryTotals([operation]).freed == 8)
}

@Test func `FR-505 an item renamed in the Trash is still found`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    #expect(rename(fixture.trash + "/" + fixture.trashed[0], fixture.trash + "/other.txt") == 0)
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
    #expect(fixture.text("Downloads/a.txt") == "text")
}

@Test func `FR-505 an item the user took out of the Trash counts as put back`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    #expect(rename(fixture.trash + "/" + fixture.trashed[0], fixture.home + "/Downloads/a.txt") == 0)
    let history = try await executor.history()
    #expect(history[0].status == .restored(1, of: 1))
    #expect(HistoryTotals(history).freed == 0)
}

@Test func `FR-505 a hard-linked file deleted from the Trash is gone, not put back`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    #expect(link(item.path, fixture.home + "/Downloads/b.txt") == 0)
    let executor = try fixture.executor()
    _ = try await executor.trash([Fixture.describe(item.path)])
    #expect(unlink(fixture.trash + "/" + fixture.trashed[0]) == 0)
    #expect(try await executor.history()[0].status == .gone)
}

@Test func `FR-505 a folder the user took out of the Trash is not gone`() async throws {
    let fixture = try Fixture()
    for name in ["a", "b", "c"] { _ = try fixture.item("Work/app/node_modules/\(name)/index.js") }
    let executor = try fixture.executor()
    _ = try await executor.trash([Fixture.describe(fixture.home + "/Work/app/node_modules", kind: .nodeModules)])
    #expect(rename(fixture.trash + "/" + fixture.trashed[0], fixture.home + "/moved") == 0)
    #expect(try await executor.history()[0].status == .restored(1, of: 1))
}

@Test func `FR-505 the folder macOS used counts as the Trash`() async throws {
    let fixture = try Fixture()
    let other = fixture.home + "/Library/Mobile Documents/.Trash"
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    let executor = try fixture.executor(FolderTrash(other))
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    #expect(try await executor.history()[0].status == .canRestore(1))
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
}

@Test func `FR-502 a parent folder renamed only in letter case does not stop the way back`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Work/app/a.txt")])
    #expect(rename(fixture.home + "/Work", fixture.home + "/work") == 0)
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
    #expect(fixture.text("work/app/a.txt") == "text")
}

@Test func `SAFE-011 a failure is counted next to a success`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    let items = try ["a", "b"].map { try fixture.item("Downloads/\($0).txt") }
    #expect(unlink(items[1].path) == 0)
    _ = try await executor.trash(items)
    let operation = try await executor.history()[0]
    #expect(operation.status == .canRestore(1))
    #expect(operation.problemCount == 1)
}

@Test func `SAFE-017 FR-506 ERR-005 a taken place is never overwritten`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash(
        [try fixture.item("Downloads/report.pdf", text: "old"), try fixture.item("Downloads/b.txt")]
    )
    _ = try fixture.item("Downloads/report.pdf", text: "new")
    let entries = try await executor.history()[0].entries

    let result = try await executor.restore(entries)
    #expect(result.lines.map(\.outcome) == [.done, .skipped(.placeTaken)])
    #expect(fixture.text("Downloads/report.pdf") == "new")
    #expect(fixture.text("Downloads/b.txt") == "text", "The rest is already back")
    #expect(try await executor.history().last?.status == .canRestore(1))

    _ = try fixture.item("Downloads/report 2.pdf", text: "also taken")
    #expect(try await executor.restore(entries, keepingBoth: true).doneCount == 1)
    #expect(fixture.text("Downloads/report 3.pdf") == "old")
    #expect(fixture.text("Downloads/report 2.pdf") == "also taken")
    #expect(try await executor.history()[0].entries[0].resultPath == fixture.home + "/Downloads/report 3.pdf")
}

@Test func `FR-507 a missing folder is created again and reported`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Work/one/two/a.txt")])
    #expect(rmdir(fixture.home + "/Work/one/two") == 0 && rmdir(fixture.home + "/Work/one") == 0)
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.done])
    #expect(result.lines[0].recreatedFolder)
    #expect(fixture.text("Work/one/two/a.txt") == "text")
}

@Test func `SAFE-006 a folder replaced by a symlink does not redirect the item`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Work/one/a.txt")])
    _ = try fixture.item("Other/x.txt")
    #expect(rmdir(fixture.home + "/Work/one") == 0)
    #expect(symlink(fixture.home + "/Other", fixture.home + "/Work/one") == 0)
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.failed(.changed)])
    #expect(fixture.text("Other/a.txt") == nil)
    #expect(fixture.trashed.count == 1)
}

@Test func `FR-512 freed and still in the Trash are counted apart`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt"), try fixture.item("Downloads/b.txt")])
    var totals = HistoryTotals(try await executor.history())
    #expect(totals.inTrash == 20)
    #expect(totals.freed == 0)
    #expect(unlink(fixture.trash + "/" + fixture.trashed[0]) == 0)
    totals = HistoryTotals(try await executor.history())
    #expect(totals.inTrash == 10)
    #expect(totals.freed == 8)
}

@Test func `FR-513 only what is really gone counts, and only in the period`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    let items = try ["gone", "back", "kept", "changed"].map { try fixture.item("Downloads/\($0).txt", text: $0) }
    try "another".write(toFile: items[3].path, atomically: false, encoding: .utf8)
    let start = Date.now
    #expect(try await executor.trash(items).doneCount == 3)
    let entries = try await executor.history()[0].entries
    #expect(unlink(try #require(entries.first { $0.name == "gone.txt" }?.trashPath)) == 0)
    #expect(try await executor.restore(entries.filter { $0.name == "back.txt" }).doneCount == 1)
    let history = try await executor.history()
    #expect(HistoryTotals(history, since: start).freed == 8)
    #expect(HistoryTotals(history, since: .now).freed == 0)
    #expect(HistoryTotals(history, since: .now).inTrash == 10, "What is in the Trash is there now")
}

// MARK: A history that somebody has changed

@Test(arguments: [
    ".ssh/authorized_keys", ".SSH/authorized_keys", ".zshrc", "Library/LaunchAgents/evil.plist",
    "Documents/x/../../.zshrc", "Library/Keychains/k", "Work/app/.git/hooks/pre-commit", "Work/app/.GIT/config",
])
func `SAFE-020 a changed history cannot put a file into a protected place`(target: String) async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Documents/x/a")
    do { _ = try await fixture.executor().trash([try fixture.item("Downloads/a.txt")]) }
    try fixture.changeHistory("source_path='\(fixture.home)/\(target)'")
    let executor = try fixture.executor()
    for keepingBoth in [false, true] {
        let result = try await executor.restore(executor.history().flatMap(\.entries), keepingBoth: keepingBoth)
        #expect(result.lines.map(\.outcome) == [.skipped(.protectedPlace)])
    }
    #expect((try? FileStatus(path: fixture.home + "/" + target)) == nil)
    #expect(fixture.trashed.count == 1, "It can still be taken out of the Trash by hand")
}

@Test(
    arguments: [".ssh/id", ".Trash/../.ssh/id", ".Trash/link/id", "Work/app/.env"],
    [#"{"notOpened":{"days":100}}"#, "sorted"]
)
func `SAFE-020 a changed history cannot take a file out of a protected place`(source: String, reason: String)
    async throws
{
    let fixture = try Fixture()
    let key = try fixture.item(source.hasSuffix(".env") ? source : ".ssh/id", text: "key")
    #expect(symlink(fixture.home + "/.ssh", fixture.trash + "/link") == 0)
    var item = try fixture.item("Downloads/a.txt")
    if reason == "sorted" { item.reason = .sorted(rule: nil) }
    do { _ = try await fixture.executor().trash([item]) }
    try fixture.changeHistory(
        "result_path='\(fixture.home)/\(source)', file_id=\(key.identity.fileID), "
            + "source_path='\(fixture.home)/Downloads/leak'"
            + (reason == "sorted" ? "; UPDATE operation SET kind='sort'" : "")
    )
    let executor = try fixture.executor()
    _ = try await executor.restore(executor.history().flatMap(\.entries))
    #expect(try String(contentsOfFile: key.path, encoding: .utf8) == "key")
    #expect(fixture.text("Downloads/leak") == nil)
}

@Test func `SAFE-021 a folder swapped right before the way back does not redirect the item`() async throws {
    let fixture = try Fixture()
    do { _ = try await fixture.executor().trash([try fixture.item("Downloads/sub/a.txt")]) }
    _ = try fixture.item(".ssh/config")
    let swap = FolderTrash(fixture.trash) { [home = fixture.home] _ in
        #expect(rmdir(home + "/Downloads/sub") == 0)
        #expect(symlink(home + "/.ssh", home + "/Downloads/sub") == 0)
    }
    let executor = try fixture.executor(swap)
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.failed(.changed)])
    #expect(fixture.text(".ssh/a.txt") == nil)
    #expect(fixture.trashed.count == 1)
}

@Test func `SAFE-021 a new folder is not made behind a symlink`() throws {
    let fixture = try Fixture()
    _ = try fixture.item("Other/x")
    #expect(symlink(fixture.home + "/Other", fixture.home + "/link") == 0)
    #expect(throws: POSIXError.self) { try LiveMutator().createFolder(fixture.home + "/link/a/b") }
    #expect((try? FileStatus(path: fixture.home + "/Other/a")) == nil)
    try LiveMutator().createFolder(fixture.home + "/Work/a/b")
    try LiveMutator().createFolder(fixture.home + "/Work/a/b")
    #expect(try FileStatus(path: fixture.home + "/Work/a/b").isFolder)
}

@Test func `SAFE-021 an object swapped in the Trash at the last moment stays there`() async throws {
    let fixture = try Fixture()
    do { _ = try await fixture.executor().trash([try fixture.item("Downloads/a.txt")]) }
    let swap = FolderTrash(fixture.trash) { source in
        guard source.contains("/.Trash/") else { return }
        #expect(rename(source, source + ".old") == 0)
        try "other".write(toFile: source, atomically: false, encoding: .utf8)
    }
    let executor = try fixture.executor(swap)
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.skipped(.changed)])
    #expect(fixture.text("Downloads/a.txt") == nil)
    #expect(fixture.trashed.count == 2)
}

@Test func `SAFE-021 a swapped object that cannot go back to the Trash is not called a taken place`() async throws {
    let fixture = try Fixture()
    do { _ = try await fixture.executor().trash([try fixture.item("Downloads/a.txt")]) }
    let place = fixture.trash + "/" + fixture.trashed[0]
    let swap = FolderTrash(fixture.trash) { source in
        if source == place { #expect(rename(source, source + ".old") == 0) }
        try "other".write(toFile: place, atomically: false, encoding: .utf8)
    }
    let executor = try fixture.executor(swap)
    let result = try await executor.restore(executor.history()[0].entries, keepingBoth: true)
    #expect(result.lines.map(\.outcome) == [.failed(.changed)])
    #expect(fixture.text("Downloads/a 2.txt") == nil, "One try, not one after another")
    let entry = try await executor.history()[0].entries[0]
    #expect(entry.resultPath == fixture.home + "/Downloads/a.txt", "The history says where it is")
}

@Test func `FR-502 a file goes back into a folder that was excluded after the cleaning`() async throws {
    let fixture = try Fixture()
    let cloud = "Library/Mobile Documents/com~apple~CloudDocs/a.txt"
    let items = [try fixture.item("Documents/Taxes/a.txt"), try fixture.item(cloud)]
    // Made while iCloud Drive was allowed.
    let configuration = Executor.Configuration(
        home: fixture.home,
        trashFolders: [fixture.trash],
        database: fixture.database,
        isDryRun: false,
        places: { [home = fixture.home] in .current(home: home, includesCloudDrive: true) },
        isStillValid: { _ in true }
    )
    do { #expect(try await Executor(configuration, mutator: FolderTrash(fixture.trash)).trash(items).doneCount == 2) }
    let executor = try fixture.executor(FolderTrash(fixture.trash), exclusions: [fixture.home + "/Documents/Taxes"])
    #expect(try await executor.restore(executor.history()[0].entries).lines.map(\.outcome) == [.done, .done])
    #expect(fixture.text("Documents/Taxes/a.txt") == "text" && fixture.text(cloud) == "text")
}

/// There the Trash is `.Trashes/501`.
@Test func `FR-505 the Trash of a home folder on another disk is recognized`() async throws {
    let fixture = try Fixture()
    let trash = fixture.root + "/.Trashes/501"
    try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
    let executor = try fixture.executor(FolderTrash(trash))
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    #expect(try await executor.history()[0].status == .canRestore(1))
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
}
