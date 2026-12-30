import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

/// Real git on temporary repositories: `app` is pushed to `remote.git`, `feat` is its linked worktree.
private struct Repository {
    let fixture: Fixture
    let git: Git
    var app: String { fixture.home + "/Work/app" }
    var feat: String { fixture.home + "/Work/feat" }

    init() throws {
        fixture = try Fixture()
        git = Git(
            executable: try #require(Git.installed).command.executable,
            environment: [
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
                "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_AUTHOR_DATE": "1700000000 +0000",
                "GIT_COMMITTER_DATE": "1700000000 +0000",
            ]
        )
        _ = try fixture.item("Work/app/.gitignore", text: ".env*\nnode_modules\ndata\n")
        try run(fixture.home, "init", "-q", "--bare", "remote.git")
        try run(app, "init", "-q", "-b", "main")
        try run(app, "add", ".")
        try run(app, "commit", "-qm", "First")
        try run(app, "remote", "add", "origin", fixture.home + "/remote.git")
        try run(app, "push", "-q", "origin", "main")
        try run(app, "worktree", "add", "-q", "-b", "feat", feat)
        try run(app, "push", "-q", "origin", "feat")
        _ = try fixture.item("Work/feat/.env", text: "KEY=ключ\n\0\u{1}")
        _ = try fixture.item("Work/feat/data/base.sqlite", text: "rows")
        _ = try fixture.item("Work/feat/node_modules/a/index.js")
    }

    @discardableResult
    func run(_ folder: String, _ arguments: String...) throws -> String {
        String(
            decoding: try git.command.run(["-c", "maintenance.auto=false", "-C", folder] + arguments).output,
            as: UTF8.self
        )
    }

    func item() throws -> Item {
        var item = try Fixture.describe(feat, kind: .worktree)
        item.reason = .worktreeInactive(days: 40)
        return item
    }

    func executor(
        _ mutator: (any Mutator)? = nil,
        database: String = "history.sqlite",
        isStillValid: @escaping @Sendable (Item) async -> Bool = { _ in true }
    )
        throws -> Executor
    {
        let home = fixture.home
        return try Executor(
            .init(
                home: home,
                trashFolders: [fixture.trash],
                database: fixture.root + "/" + database,
                isDryRun: mutator is DryRunMutator,
                places: { .current(home: home) },
                isStillValid: isStillValid
            ),
            mutator: mutator ?? FolderTrash(fixture.trash),
            git: git
        )
    }

    var exists: Bool { (try? FileStatus(path: feat)) != nil }
    var branches: String { get throws { try run(app, "branch", "--format=%(refname:short)") } }
}

@Test func `FR-107 FR-108 FR-109 a worktree goes away and comes back with its env file`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    let result = try await executor.trash([try repository.item()])
    #expect(result.lines.map(\.outcome) == [.done])
    #expect(!repository.exists)
    #expect(try repository.branches == "feat\nmain\n")
    #expect(repository.fixture.trashed.count == 2, ".env and data, not node_modules")

    let operation = try await executor.history()[0]
    #expect(operation.status == .canRestore(3))
    let back = try await executor.restore(operation.entries)
    #expect(back.lines.map(\.outcome) == [.done, .done, .done])
    #expect(back.lines.map(\.isDetached) == [false, false, false])
    #expect(repository.fixture.text("Work/feat/.env") == "KEY=ключ\n\0\u{1}")
    #expect(repository.fixture.text("Work/feat/data/base.sqlite") == "rows")
    #expect(try repository.run(repository.feat, "branch", "--show-current") == "feat\n")
    #expect(try repository.run(repository.feat, "status", "--porcelain") == "")
}

@Test func `FR-109 a branch that has moved is left alone and the commit comes back detached`() async throws {
    let repository = try Repository()
    let commit = try repository.run(repository.feat, "rev-parse", "HEAD")
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    try repository.run(repository.app, "checkout", "-q", "feat")
    try repository.run(repository.app, "commit", "-q", "--allow-empty", "-m", "Next")
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines[0].outcome == .done)
    #expect(result.lines[0].isDetached)
    #expect(try repository.run(repository.feat, "rev-parse", "HEAD") == commit)
    #expect(try repository.run(repository.app, "rev-parse", "feat") != commit)
}

@Test func `FR-109 without the commit only the ignored files can come back`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    try FileManager.default.removeItem(atPath: repository.app + "/.git/objects")
    try FileManager.default.createDirectory(
        atPath: repository.app + "/.git/objects",
        withIntermediateDirectories: true
    )
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.failed(.commitMissing), .done, .done])
    #expect(repository.fixture.text("Work/feat/.env") != nil)
}

@Test func `FR-109 a file does not take the place of its worktree`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    let file = try #require(try await executor.history()[0].entries.first { $0.kind == .file })
    #expect(try await executor.restore([file]).lines.map(\.outcome) == [.skipped(.worktreeNotRestored)])
    #expect(!repository.exists)
}

@Test func `SAFE-017 a worktree is not restored over something else`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    _ = try repository.fixture.item("Work/feat/other.txt", text: "other")
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(
        result.lines.map(\.outcome) == [
            .skipped(.placeTaken), .skipped(.worktreeNotRestored), .skipped(.worktreeNotRestored),
        ]
    )
    #expect(repository.fixture.text("Work/feat/other.txt") == "other")
}

@Test func `FR-107 when git refuses, the files return`() async throws {
    let repository = try Repository()
    // Locked while the files are being moved, so git itself has to refuse.
    let mutator = FolderTrash(
        repository.fixture.trash,
        after: { path in
            if path.hasSuffix("data") { _ = try? repository.run(repository.app, "worktree", "lock", repository.feat) }
        }
    )
    let executor = try repository.executor(mutator)
    let result = try await executor.trash([try repository.item()])
    guard case .failed(.git(let message)) = result.lines[0].outcome else {
        Issue.record("\(result.lines[0].outcome)")
        return
    }
    #expect(message.contains("locked"))
    #expect(repository.fixture.text("Work/feat/.env") != nil)
    #expect(repository.fixture.text("Work/feat/data/base.sqlite") == "rows")
    #expect(repository.fixture.trashed.isEmpty)
    #expect(try await executor.history()[0].status == .nothingDone)
    // The folder has a new date now. That must not stop the next attempt.
    try repository.run(repository.app, "worktree", "unlock", repository.feat)
    let next = try await repository.executor(database: "next.sqlite").trash([try repository.item()])
    #expect(next.lines.map(\.outcome) == [.done])
}

/// What git deletes silently: a new ignored file, and a new file hidden from `git status` by the user's settings.
@Test(arguments: ["data/late.sqlite", "new.txt"])
func `FR-107 a file that appears during the cleaning is not lost`(name: String) async throws {
    let repository = try Repository()
    try repository.run(repository.app, "config", "status.showUntrackedFiles", "no")
    let late = repository.feat + "/" + name
    let mutator = FolderTrash(
        repository.fixture.trash,
        after: { path in
            guard path.contains("/.Trash/"), path.hasSuffix("data") else { return }
            let folder = (late as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data("late".utf8).write(to: URL(filePath: late))
        }
    )
    let executor = try repository.executor(mutator)
    #expect(try await executor.trash([try repository.item()]).lines.map(\.outcome) == [.skipped(.changed)])
    #expect(repository.fixture.text("Work/feat/" + name) == "late")
    #expect(repository.fixture.text("Work/feat/.env") != nil)
    // Whatever could not go back is still in the Trash and in the history.
    if name == "new.txt" { #expect(repository.fixture.trashed.isEmpty) }
}

@Test func `FR-107 git itself refuses new files whatever the user's settings are`() throws {
    let repository = try Repository()
    try repository.run(repository.app, "config", "status.showUntrackedFiles", "no")
    _ = try repository.fixture.item("Work/feat/new.txt")
    #expect(throws: Command.Failure.self) {
        try LiveMutator().removeWorktree(repository.feat, of: repository.app, git: repository.git)
    }
    #expect(repository.fixture.text("Work/feat/new.txt") != nil)
}

@Test func `FR-109 a worktree git deleted only halfway can be made again`() async throws {
    let repository = try Repository()
    let locked = repository.feat + "/node_modules/a"
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
    let executor = try repository.executor()
    let line = try await executor.trash([try repository.item()]).lines[0]
    #expect(line.outcome == .done && line.hasLeftovers)
    #expect(repository.exists)
    let operation = try await executor.history()[0]
    #expect(operation.entries.first { $0.kind == .worktree }?.problem == .leftovers)

    // The rest of the folder is in the way, so it comes back next to it, with its files.
    let back = try await executor.restore(operation.entries, keepingBoth: true)
    #expect(back.lines.map(\.outcome) == [.done, .done, .done])
    #expect(repository.fixture.text("Work/feat 2/.env") == "KEY=ключ\n\0\u{1}")
    #expect(repository.fixture.text("Work/feat 2/data/base.sqlite") == "rows")
    #expect(try repository.run(repository.feat + " 2", "branch", "--show-current") == "feat\n")
}

@Test func `FR-109 a branch that is being rebased elsewhere does not stop undo`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    // `feat` and `main` change the same line, so the rebase stops on a conflict.
    for (folder, text) in [(repository.feat, "feat"), (repository.app, "main")] {
        try Data(text.utf8).write(to: URL(filePath: folder + "/same.txt"))
        try repository.run(folder, "add", "same.txt")
        try repository.run(folder, "commit", "-qm", text)
    }
    _ = try await executor.trash([try repository.item()])
    let other = repository.fixture.home + "/Work/other"
    try repository.run(repository.app, "worktree", "add", "-q", other, "feat")
    #expect(throws: Command.Failure.self) { try repository.run(other, "rebase", "main") }
    let result = try await executor.restore(executor.history()[0].entries)
    #expect(result.lines.map(\.outcome) == [.done, .done, .done])
    #expect(result.lines[0].isDetached)
}

@Test func `FR-109 files go back when the user has made the worktree again`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    try repository.run(repository.app, "worktree", "add", "-q", repository.feat, "feat")
    let files = try await executor.history()[0].entries.filter { $0.kind != .worktree }
    #expect(try await executor.restore(files).lines.map(\.outcome) == [.done, .done])
    #expect(repository.fixture.text("Work/feat/.env") != nil)
}

@Test func `SAFE-002 when the history breaks, every file returns to the worktree`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    // No result can be written from the second file on.
    try await executor.failUpdates(of: "/data")
    let result = try? await executor.trash([try repository.item()])
    #expect(result?.doneCount ?? 0 == 0)
    #expect(repository.fixture.text("Work/feat/.env") != nil)
    #expect(repository.fixture.text("Work/feat/data/base.sqlite") == "rows")
}

@Test func `FR-107 when one file cannot go to the Trash, nothing is removed`() async throws {
    let repository = try Repository()
    // `.env` goes first and has to come back.
    let mutator = FolderTrash(
        repository.fixture.trash,
        before: { if $0.hasSuffix("/feat/data") { throw POSIXError(.EACCES) } }
    )
    let result = try await repository.executor(mutator).trash([try repository.item()])
    #expect(result.lines.map(\.outcome) == [.failed(.noPermission)])
    #expect(repository.fixture.text("Work/feat/.env") != nil)
    #expect(repository.fixture.text("Work/feat/data/base.sqlite") == "rows")
    #expect(repository.fixture.trashed.isEmpty)
}

@Test func `SAFE-004 a worktree is checked again with the rules of the scanner`() async throws {
    let repository = try Repository()
    let home = repository.fixture.home
    let executor = try repository.executor { item in
        await DevelopmentScanner(
            ScanSettings(home: home, projectFolders: [], thresholds: Thresholds(), places: .current(home: home))
        )
        .isStillValid(item)
    }
    // The ignored files are new, so someone works here.
    #expect(try await executor.trash([try repository.item()]).lines.map(\.outcome) == [.skipped(.reasonExpired)])
    #expect(repository.exists)
}

@Test func `SAFE-014 a dry run leaves the worktree alone`() async throws {
    let repository = try Repository()
    let executor = try repository.executor(DryRunMutator())
    #expect(try await executor.trash([try repository.item()]).lines.map(\.outcome) == [.shown])
    #expect(repository.exists)
    #expect(repository.fixture.text("Work/feat/.env") != nil)
}

@Test func `FR-701 stopping lets the current worktree finish`() async throws {
    let repository = try Repository()
    let executor = try repository.executor { _ in
        withUnsafeCurrentTask { $0?.isCancelled } == false
    }
    let items = [try repository.item(), try repository.fixture.item("Downloads/a.txt")]
    let task = Task {
        try await executor.trash(items) { progress in
            if progress.completed == 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    let result = try await task.value
    #expect(result.lines.map(\.outcome) == [.done])
    #expect(result.notStarted.map(\.name) == ["a.txt"])
    #expect(!repository.exists)
}

@Test func `SAFE-003 a crash around the removal of a worktree is settled`() async throws {
    let repository = try Repository()
    func crash(_ change: () throws -> Void) async throws -> EntryState {
        do {
            let journal = try Journal(path: repository.fixture.database)
            let operation = try journal.addOperation(.trash, undoOf: nil, at: .now)
            _ = try journal.addIntent(
                try repository.item(),
                linkCount: 1,
                worktree: WorktreeRecord(repository: repository.app, branch: "feat", commit: "x"),
                operation: operation,
                volumeUUID: "x",
                at: .now
            )
        }
        try change()
        return try await repository.executor().history()[0].entries[0].state
    }
    #expect(try await crash {} == .skipped)
    let tracked = repository.feat + "/.gitignore"
    #expect(try await crash { try FileManager.default.removeItem(atPath: tracked) } == .unknown, "Deleted halfway")
    try repository.run(repository.feat, "checkout", ".")
    #expect(try await crash { try repository.run(repository.app, "worktree", "remove", repository.feat) } == .done)
}

@Test func `SAFE-016 a folder with a repository inside is refused`() async throws {
    let fixture = try Fixture()
    for name in ["node_modules", "folder", "cache"] { _ = try fixture.item("Work/\(name)/lib/.git/HEAD") }
    let result = try await fixture.executor().trash([
        Fixture.describe(fixture.home + "/Work/node_modules", kind: .nodeModules),
        Fixture.describe(fixture.home + "/Work/folder", kind: .folder),
        // Package managers keep clones in their caches.
        Fixture.describe(fixture.home + "/Work/cache", kind: .cache),
    ])
    #expect(result.lines.map(\.outcome) == [.skipped(.containsRepository), .skipped(.containsRepository), .done])
}
