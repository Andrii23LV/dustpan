import Darwin
import DustpanModel
import Foundation
import SQLite3
import Testing

@testable import DustpanExecution

@Test func `ERR-007 a damaged history is refused`() async throws {
    let fixture = try Fixture()
    try Data(repeating: 7, count: 8192).write(to: URL(filePath: fixture.database))
    #expect(throws: JournalError.self) { try fixture.executor() }
}

@Test func `ERR-007 damage inside an existing history is noticed`() async throws {
    let fixture = try Fixture()
    var executor: Executor? = try fixture.executor()
    _ = try await executor?.trash(try (0..<50).map { try fixture.item("Downloads/\($0).txt") })
    executor = nil
    let file = try FileHandle(forUpdating: URL(filePath: fixture.database))
    let size = try file.seekToEnd()
    try file.seek(toOffset: 4096)
    try file.write(contentsOf: Data(repeating: 0xAB, count: Int(size) - 4096))
    try file.close()
    #expect(throws: JournalError.self) { try fixture.executor() }
}

@Test func `ERR-007 a read-only history is refused`() async throws {
    let fixture = try Fixture()
    var executor: Executor? = try fixture.executor()
    _ = try await executor?.history()
    executor = nil
    chmod(fixture.database, 0o400)
    #expect(throws: JournalError.self) { try fixture.executor() }
}

@Test func `ERR-007 a second copy of the app cannot use the same history`() async throws {
    let fixture = try Fixture()
    let first = try fixture.executor()
    #expect(throws: JournalError.self) { try fixture.executor() }
    _ = try await first.history()
}

@Test func `FR-510 a history from a newer version is left alone`() throws {
    let fixture = try Fixture()
    var database: OpaquePointer?
    #expect(sqlite3_open(fixture.database, &database) == SQLITE_OK)
    #expect(sqlite3_exec(database, "PRAGMA user_version=99", nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
    let error = #expect(throws: JournalError.self) { try fixture.executor() }
    #expect(error?.code == SQLITE_SCHEMA)
}

@Test func `FR-510 a history from the first version is upgraded`() async throws {
    let fixture = try Fixture()
    var executor: Executor? = try fixture.executor()
    _ = try await executor?.trash([try fixture.item("Downloads/a.txt")])
    executor = nil
    var database: OpaquePointer?
    #expect(sqlite3_open(fixture.database, &database) == SQLITE_OK)
    let downgrade =
        ["link_count", "worktree", "docker"].map { "ALTER TABLE entry DROP COLUMN \($0);" }.joined()
        + "PRAGMA user_version=1"
    #expect(sqlite3_exec(database, downgrade, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
    let again = try fixture.executor()
    #expect(try await again.restore(again.history()[0].entries).doneCount == 1)
}

@Test func `FR-510 the history survives a restart`() async throws {
    let fixture = try Fixture()
    var executor: Executor? = try fixture.executor()
    _ = try await executor?.trash([try fixture.item("Downloads/a.txt")])
    executor = nil
    let again = try fixture.executor()
    #expect(try await again.restore(again.history()[0].entries).doneCount == 1)
    #expect(fixture.text("Downloads/a.txt") == "text")
}

@Test func `FR-508 old operations are forgotten, files stay in the Trash`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a.txt")])
    try await executor.forgetHistory(before: .now - 60)
    #expect(try await executor.history().count == 1)
    try await executor.forgetHistory(before: .now + 60)
    #expect(try await executor.history().isEmpty)
    #expect(fixture.trashed.count == 1)
}

@Test func `FR-509 export keeps names with commas, quotes and line breaks`() async throws {
    let fixture = try Fixture()
    let executor = try fixture.executor()
    _ = try await executor.trash([try fixture.item("Downloads/a, \"b\"\nc.txt")])
    let history = try await executor.history()
    let csv = String(decoding: try history.csv(), as: UTF8.self)
    #expect(csv.hasPrefix("operation,date,action,kind,path,resultPath,size,state,reason,problem\r\n"))
    #expect(csv.contains("a, \"\"b\"\"\nc.txt\","))
    let rows = try #require(try JSONSerialization.jsonObject(with: history.json()) as? [[String: Any]])
    #expect(rows.count == 1)
    #expect((rows[0]["path"] as? String)?.hasSuffix("a, \"b\"\nc.txt") == true)
    #expect(rows[0]["state"] as? String == "done")
}

@Test(arguments: ["=1+1", "+1", "-1", "@SUM(1)", "\t=1", "\r=1"])
func `FR-509 SAFE-023 a cell of the export is never a formula`(text: String) async throws {
    let fixture = try Fixture()
    do { _ = try await fixture.executor().trash([try fixture.item("Downloads/a.txt")]) }
    try fixture.changeHistory("source_path='\(text)'")
    let csv = String(decoding: try await fixture.executor().history().csv(), as: UTF8.self)
    #expect(csv.contains(",\"'\(text)\","))
}

enum CrashPoint: String, CaseIterable, Codable, Sendable { case beforeMove, afterMove }

private func crashing(_ point: CrashPoint, trash: String) -> FolderTrash {
    let crash: @Sendable (String) -> Void = { _ in
        kill(getpid(), SIGKILL)
        // The signal may arrive a moment later.
        while true { pause() }
    }
    return point == .beforeMove ? FolderTrash(trash, before: crash) : FolderTrash(trash, after: crash)
}

@Test(arguments: CrashPoint.allCases)
func `SAFE-003 a crash while trashing is settled at the next launch`(point: CrashPoint) async throws {
    let fixture = try Fixture()
    let path = try fixture.item("Downloads/a.txt").path
    await #expect(processExitsWith: .signal(SIGKILL)) { [root = fixture.root as String, path = path as String, point] in
        let executor = try Fixture.executor(root: root, crashing(point, trash: root + "/home/.Trash"))
        _ = try await executor.trash([Fixture.describe(path)])
    }
    let executor = try fixture.executor()
    let entry = try await executor.history()[0].entries[0]
    if point == .beforeMove {
        #expect(entry.state == .skipped)
        #expect(entry.problem == .interrupted)
        #expect(fixture.text("Downloads/a.txt") == "text")
    } else {
        #expect(entry.state == .done)
        #expect(try await executor.restore([entry]).doneCount == 1)
        #expect(fixture.text("Downloads/a.txt") == "text")
    }
}

@Test(arguments: CrashPoint.allCases)
func `SAFE-003 a crash while putting back is settled at the next launch`(point: CrashPoint) async throws {
    let fixture = try Fixture()
    var executor: Executor? = try fixture.executor()
    _ = try await executor?.trash([try fixture.item("Downloads/a.txt")])
    executor = nil
    await #expect(processExitsWith: .signal(SIGKILL)) { [root = fixture.root as String, point] in
        let executor = try Fixture.executor(root: root, crashing(point, trash: root + "/home/.Trash"))
        _ = try await executor.restore(executor.history()[0].entries)
    }
    let again = try fixture.executor()
    let history = try await again.history()
    #expect(history[0].entries[0].state == (point == .beforeMove ? .skipped : .done))
    #expect(history[1].status == (point == .beforeMove ? .canRestore(1) : .restored(1, of: 1)))
    #expect(fixture.text("Downloads/a.txt") == (point == .beforeMove ? nil : "text"))
}

@Test func `SAFE-003 an object that vanished during a crash is reported as unknown`() async throws {
    let fixture = try Fixture()
    let path = try fixture.item("Downloads/a.txt").path
    await #expect(processExitsWith: .signal(SIGKILL)) { [root = fixture.root as String, path = path as String] in
        let executor = try Fixture.executor(root: root, crashing(.beforeMove, trash: root + "/home/.Trash"))
        _ = try await executor.trash([Fixture.describe(path)])
    }
    #expect(unlink(path) == 0)
    #expect(try await fixture.executor().history()[0].status == .unknown)
}
