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
