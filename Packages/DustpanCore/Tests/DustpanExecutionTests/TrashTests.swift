import Darwin
import DustpanModel
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

@Test func `FR-500 a trashed item is recorded with everything needed to put it back`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    let executor = try fixture.executor()
    let result = try await executor.trash([item])
    #expect(result.doneCount == 1)
    #expect(fixture.text("Downloads/a.txt") == nil)

    let operation = try #require(try await executor.history().first)
    let entry = try #require(operation.entries.first)
    #expect(operation.status == .canRestore(1))
    #expect(entry.sourcePath == item.path)
    #expect(entry.resultPath == fixture.trash + "/" + fixture.trashed[0])
    #expect(entry.reason == item.reason)
    #expect(entry.size == 10)
}

@Test func `SAFE-002 no history, no action`() async throws {
    let fixture = try Fixture()
    let items = try (0..<200).map { try fixture.item("Downloads/\($0)-\(String(repeating: "x", count: 150)).txt") }
    let executor = try fixture.executor()
    try await executor.stopJournalGrowth()
    let result = try? await executor.trash(items)

    #expect(result?.journalError != nil)
    let left = items.filter { FileManager.default.fileExists(atPath: $0.path) }.count
    #expect(left > 0, "The operation must stop when the history is full")
    #expect(left + fixture.trashed.count == items.count)
    #expect(result?.unfinished.count == left)
}

@Test func `SAFE-002 nothing is moved when the first intent cannot be written`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    let executor = try fixture.executor()
    try await executor.breakJournal()
    await #expect(throws: JournalError.self) { try await executor.trash([item]) }
    #expect(fixture.text("Downloads/a.txt") == "text")
    #expect(fixture.trashed.isEmpty)
}

@Test func `SAFE-004 a changed or replaced item is skipped and the rest is done`() async throws {
    let fixture = try Fixture()
    let changed = try fixture.item("Downloads/changed.txt")
    let replaced = try fixture.item("Downloads/replaced.txt")
    let missing = try fixture.item("Downloads/missing.txt")
    let active = try fixture.item("Work/active.txt")
    let good = try fixture.item("Downloads/good.txt")
    try "longer text".write(toFile: changed.path, atomically: false, encoding: .utf8)
    try "text".write(toFile: replaced.path, atomically: true, encoding: .utf8)
    #expect(unlink(missing.path) == 0)

    let executor = try fixture.executor(FolderTrash(fixture.trash)) { !$0.path.contains("/Work/") }
    let result = try await executor.trash([changed, replaced, missing, active, good])
    #expect(
        result.lines.map(\.outcome) == [
            .skipped(.changed), .skipped(.changed), .skipped(.missing), .skipped(.reasonExpired), .done,
        ]
    )
    #expect(fixture.text("Downloads/changed.txt") == "longer text")
    #expect(fixture.text("Downloads/replaced.txt") == "text")
    #expect(fixture.trashed.count == 1)
}

@Test func `SAFE-004 a folder that changed after the scan is skipped`() async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Work/app/node_modules/a.js")
    let folder = try Fixture.describe(fixture.home + "/Work/app/node_modules", kind: .nodeModules)
    _ = try fixture.item("Work/app/node_modules/b.js")
    let result = try await fixture.executor().trash([folder])
    #expect(result.lines.map(\.outcome) == [.skipped(.changed)])
}

@Test func `SAFE-004 an object swapped at the last moment goes straight back`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    let path = item.path
    let isFirst = Flag()
    let mutator = FolderTrash(
        fixture.trash,
        before: { _ in
            if isFirst.take() { try "someone else's".write(toFile: path, atomically: true, encoding: .utf8) }
        }
    )
    let result = try await fixture.executor(mutator).trash([item])
    #expect(result.lines.map(\.outcome) == [.skipped(.changed)])
    #expect(fixture.text("Downloads/a.txt") == "someone else's")
    #expect(fixture.trashed.isEmpty)
}

@Test func `SAFE-004 a swapped object that cannot go back stays restorable`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    let path = item.path
    let isFirst = Flag()
    let mutator = FolderTrash(
        fixture.trash,
        before: { source in
            // Another program replaces the file before the move and writes the path again after it.
            if isFirst.take() {
                try "other version".write(toFile: path, atomically: true, encoding: .utf8)
            } else if source != path {
                try "third version".write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    )
    let executor = try fixture.executor(mutator)
    let result = try await executor.trash([item])
    #expect(result.lines.map(\.outcome) == [.failed(.changed)])
    let operation = try await executor.history()[0]
    #expect(operation.status == .canRestore(1))
    #expect(operation.problemCount == 1)
    #expect(try await executor.restore(operation.entries, keepingBoth: true).doneCount == 1)
    #expect(fixture.text("Downloads/a 2.txt") == "other version")
    // The failure stays visible after the object is back (SAFE-011).
    #expect(try await executor.history().last?.problemCount == 1)
}

@Test func `SAFE-005 an exclusion added through a symlink protects the real folder`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Code/keep/a.txt")
    #expect(symlink(fixture.home + "/Code", fixture.home + "/Work") == 0)
    let executor = try fixture.executor(FolderTrash(fixture.trash), exclusions: [fixture.home + "/Work/keep"])
    #expect(try await executor.trash([item]).lines.map(\.outcome) == [.skipped(.protectedPlace)])
}

@Test func `SAFE-005 the app never removes itself`() {
    let places = ProtectedPlaces.current(home: "/Users/me")
    #expect(places.contains(Bundle.main.bundlePath))
    let home = (Bundle.main.bundlePath as NSString).deletingLastPathComponent
    #expect(ProtectedPlaces.current(home: home).contains(Bundle.main.bundlePath))
    #expect(!ProtectedPlaces(home: home).contains(home + "/some.app"))
}

@Test func `SAFE-005 a folder with a media library inside is refused`() async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Pictures/Old Mac/deep/Photos Library.photoslibrary/a.heic")
    _ = try fixture.item("Pictures/Plain/a.jpg")
    let executor = try fixture.executor()
    // Whatever the scanner calls it.
    for kind in ItemKind.allCases {
        let result = try await executor.trash([Fixture.describe(fixture.home + "/Pictures/Old Mac", kind: kind)])
        // It is not a worktree either.
        let problem = kind == .worktree ? Problem.reasonExpired : .protectedPlace
        #expect(result.lines.map(\.outcome) == [.skipped(problem)])
    }
    let plain = try await executor.trash([Fixture.describe(fixture.home + "/Pictures/Plain", kind: .folder)])
    #expect(plain.doneCount == 1)
}

@Test func `SAFE-005 a folder that cannot be checked inside is refused`() async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Pictures/Old/closed/a.jpg")
    let closed = fixture.home + "/Pictures/Old/closed"
    #expect(chmod(closed, 0) == 0)
    defer { chmod(closed, 0o700) }
    let result = try await fixture.executor().trash([
        Fixture.describe(fixture.home + "/Pictures/Old", kind: .folder)
    ])
    #expect(result.lines.map(\.outcome) == [.skipped(.noPermission)])
}

@Test func `SAFE-005 the executor refuses protected places whatever the scanner says`() async throws {
    let fixture = try Fixture()
    let ssh = try fixture.item(".ssh/id_ed25519")
    var dots = ssh
    dots.path = fixture.home + "/Downloads/../.ssh/id_ed25519"
    var link = ssh
    _ = try fixture.item("Downloads/x.txt")
    #expect(symlink(fixture.home + "/.ssh", fixture.home + "/Downloads/link") == 0)
    link.path = fixture.home + "/Downloads/link/id_ed25519"
    let excluded = try fixture.item("Work/keep/a.txt")
    let downloads = try Fixture.describe(fixture.home + "/Downloads", kind: .folder)

    let executor = try fixture.executor(FolderTrash(fixture.trash), exclusions: [fixture.home + "/Work/keep"])
    let result = try await executor.trash([ssh, dots, link, excluded, downloads])
    #expect(result.lines.map(\.outcome) == Array(repeating: .skipped(.protectedPlace), count: 5))
    #expect(fixture.text(".ssh/id_ed25519") == "text")
    #expect(fixture.trashed.isEmpty)
}

@Test func `SAFE-006 the link is removed, not its target`() async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Work/target/a.txt")
    #expect(symlink(fixture.home + "/Work/target", fixture.home + "/Work/link") == 0)
    let result = try await fixture.executor().trash([Fixture.describe(fixture.home + "/Work/link")])
    #expect(result.doneCount == 1)
    #expect(fixture.text("Work/target/a.txt") == "text")
    #expect(try FileStatus(path: fixture.trash + "/" + fixture.trashed[0]).isSymlink)
}

@Test func `SAFE-011 one failure does not stop the rest and is not hidden`() async throws {
    let fixture = try Fixture()
    let items = try ["a", "b", "c"].map { try fixture.item("Downloads/\($0).txt") }
    let mutator = FolderTrash(fixture.trash, before: { if $0.hasSuffix("b.txt") { throw POSIXError(.EIO) } })
    let executor = try fixture.executor(mutator)
    let result = try await executor.trash(items)
    let problem = Problem.system(code: Int(EIO), domain: NSPOSIXErrorDomain)
    #expect(result.lines.map(\.outcome) == [.done, .failed(problem), .done])
    #expect(result.unfinished == [items[1]])
    let entries = try await executor.history()[0].entries
    #expect(entries.map(\.state) == [.done, .failed, .done])
    #expect(entries[1].problem == problem)
}

@Test func `ERR-001 trying again takes only what is left`() async throws {
    let fixture = try Fixture()
    let items = try ["a", "b"].map { try fixture.item("Downloads/\($0).txt") }
    let isFirst = Flag()
    let mutator = FolderTrash(fixture.trash, before: { _ in if isFirst.take() { throw POSIXError(.EBUSY) } })
    let executor = try fixture.executor(mutator)
    let first = try await executor.trash(items)
    let second = try await executor.trash(first.unfinished)
    #expect(second.lines.map(\.subject) == [items[0]])
    #expect(second.doneCount == 1)
    #expect(fixture.trashed.count == 2)
}

@Test func `SAFE-013 missing permission is an error, not a password prompt`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Work/locked/a.txt")
    chmod(fixture.home + "/Work/locked", 0o500)
    defer { chmod(fixture.home + "/Work/locked", 0o700) }
    let result = try await fixture.executor().trash([item])
    #expect(result.lines.map(\.outcome) == [.failed(.noPermission)])
}

@Test func `SAFE-014 a dry run changes nothing`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/a.txt")
    let executor = try fixture.executor(DryRunMutator())
    let result = try await executor.trash([item])
    #expect(result.lines.map(\.outcome) == [.shown])
    #expect(fixture.text("Downloads/a.txt") == "text")
    let operation = try await executor.history()[0]
    #expect(operation.entries[0].state == .shown)
    #expect(operation.status == .nothingDone)
}

@Test func `SAFE-018 a secret file is never removed on its own`() async throws {
    let fixture = try Fixture()
    let items = try [".env", "server.pem", "a.key", "b.p12", "c.jks"].map { try fixture.item("Work/app/\($0)") }
    let result = try await fixture.executor().trash(items)
    #expect(result.lines.map(\.outcome) == Array(repeating: .skipped(.secretFile), count: 5))
    #expect(fixture.trashed.isEmpty)
}

@Test func `FR-701 stopping finishes the current item and does not start the next`() async throws {
    let fixture = try Fixture()
    let items = try (1...5).map { try fixture.item("Downloads/\($0).txt") }
    let executor = try fixture.executor()
    let task = Task {
        try await executor.trash(items) { progress in
            if progress.completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    let result = try await task.value
    #expect(result.doneCount == 2)
    #expect(result.notStarted == Array(items[2...]))
    #expect(try await executor.history()[0].status == .canRestore(2))
}

@Test func `FR-700 progress counts finished items`() async throws {
    let fixture = try Fixture()
    let items = try ["a", "b"].map { try fixture.item("Downloads/\($0).txt") }
    let seen = Log()
    _ = try await fixture.executor().trash(items) { seen.add($0) }
    #expect(
        seen.all == [
            OperationProgress(completed: 0, total: 2, current: "a.txt"),
            OperationProgress(completed: 1, total: 2, current: "b.txt", last: .done),
            OperationProgress(completed: 2, total: 2, current: nil, last: .done),
        ]
    )
}

@Test func `FR-500 the real Trash works both ways`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/dustpan-test-\(UUID().uuidString).txt")
    let configuration = Executor.Configuration(
        home: fixture.home,
        trashFolders: [NSHomeDirectory() + "/.Trash"],
        database: fixture.database,
        isDryRun: false,
        places: { ProtectedPlaces(home: fixture.home) },
        isStillValid: { _ in true }
    )
    let executor = try Executor(configuration)
    #expect(try await executor.trash([item]).doneCount == 1)
    #expect(!FileManager.default.fileExists(atPath: item.path))
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
    #expect(try FileStatus(path: item.path).identity.fileID == item.identity.fileID)
}

extension Executor {
    /// SQLite reports a full disk as soon as the file has to grow.
    func stopJournalGrowth() throws { try journal.execute("PRAGMA max_page_count=1") }
    /// No result can be written for paths that end like this.
    func failUpdates(of suffix: String) throws {
        try journal.execute(
            """
            CREATE TRIGGER broken BEFORE UPDATE ON entry WHEN NEW.source_path LIKE '%\(suffix)'
            BEGIN SELECT RAISE(ABORT, 'broken'); END
            """
        )
    }
    func breakJournal() throws { try journal.execute("PRAGMA query_only=1") }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = true
    func take() -> Bool {
        lock.withLock {
            defer { isSet = false }
            return isSet
        }
    }
}

final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [OperationProgress] = []
    func add(_ item: OperationProgress) { lock.withLock { items.append(item) } }
    var all: [OperationProgress] { lock.withLock { items } }
}

@Test func `SAFE-008 nothing is taken out of a built app`() async throws {
    let fixture = try Fixture()
    _ = try fixture.item("Work/app/dist/My.app/Contents/Resources/node_modules/a/index.js")
    let item = try Fixture.describe(
        fixture.home + "/Work/app/dist/My.app/Contents/Resources/node_modules",
        kind: .nodeModules
    )
    #expect(try await fixture.executor().trash([item]).lines.map(\.outcome) == [.skipped(.protectedPlace)])
}

@Test func `SAFE-021 what came through a swapped folder goes back where it was`() async throws {
    let fixture = try Fixture()
    let item = try fixture.item("Downloads/sub/a.txt", text: "old")
    _ = try fixture.item("Work/a.txt", text: "precious")
    let swap = FolderTrash(fixture.trash) { [home = fixture.home] source in
        guard source.hasSuffix("sub/a.txt") else { return }
        #expect(rename(home + "/Downloads/sub", home + "/Downloads/sub2") == 0)
        #expect(symlink(home + "/Work", home + "/Downloads/sub") == 0)
    }
    // macOS follows such a symlink, so this one does too.
    let result = try await fixture.executor(swap.followingSymlinks).trash([item])
    #expect(result.lines.map(\.outcome) == [.skipped(.changed)])
    #expect(fixture.text("Work/a.txt") == "precious")
    #expect(fixture.trashed.isEmpty)
}
