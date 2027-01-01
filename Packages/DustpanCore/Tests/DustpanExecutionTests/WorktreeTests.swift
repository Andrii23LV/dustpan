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

    init(git executable: String? = nil) throws {
        fixture = try Fixture()
        git = Git(
            executable: try executable ?? #require(Git.installed).command.executable,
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

@Test func `FR-513 the files of a worktree count when they leave the Trash, and once`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    var item = try repository.item()
    item.guaranteedSize = 1_000_000
    _ = try await executor.trash([item])
    let history = try await executor.history()
    let files = history[0].entries.filter { $0.kind != .worktree }.reduce(0) { $0 + $1.guaranteedSize }
    #expect(files > 0 && HistoryTotals(history).freed == 1_000_000 - files)
    for name in repository.fixture.trashed {
        try FileManager.default.removeItem(atPath: repository.fixture.trash + "/" + name)
    }
    #expect(try await HistoryTotals(executor.history()).freed == 1_000_000)
}

@Test func `FR-513 node_modules cleaned before its worktree counts once, whatever became of it`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    var worktree = try repository.item()
    worktree.guaranteedSize = 1_000_000
    func modules() throws -> Item {
        _ = try repository.fixture.item("Work/feat/node_modules/a/index.js")
        var item = try Fixture.describe(repository.feat + "/node_modules", kind: .nodeModules)
        item.guaranteedSize = 600_000
        return item
    }
    // Cleaned twice since the worktree was made. Its size had only the last one in it.
    for _ in 1...2 { #expect(try await executor.trash([modules()]).doneCount == 1) }
    #expect(try await executor.trash([worktree]).doneCount == 1)
    let history = try await executor.history()
    let files = history[0].entries.filter { $0.reason == .ignoredInWorktree }.reduce(0) { $0 + $1.guaranteedSize }
    #expect(HistoryTotals(history).freed == 400_000 - files)
}

@Test func `FR-513 a folder put back before its worktree went away is freed with it`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    var modules = try Fixture.describe(repository.feat + "/node_modules", kind: .nodeModules)
    modules.guaranteedSize = 600_000
    _ = try await executor.trash([modules])
    #expect(try await executor.restore(executor.history()[0].entries).doneCount == 1)
    var worktree = try repository.item()
    worktree.guaranteedSize = 1_000_000
    _ = try await executor.trash([worktree])
    let history = try await executor.history()
    let files = history[0].entries.filter { $0.reason == .ignoredInWorktree }.reduce(0) { $0 + $1.guaranteedSize }
    #expect(HistoryTotals(history).freed == 1_000_000 - files)
}

@Test func `FR-513 a file whose way was lost is not called freed`() async throws {
    let repository = try Repository()
    let trash = repository.fixture.trash
    let executor = try repository.executor(
        FolderTrash(
            trash,
            after: { _ in
                // Nothing is where the Trash said, so the entry of the file is unknown.
                for name in try FileManager.default.contentsOfDirectory(atPath: trash) where !name.hasSuffix(".moved") {
                    try FileManager.default.moveItem(atPath: trash + "/" + name, toPath: trash + "/" + name + ".moved")
                }
            }
        )
    )
    var worktree = try repository.item()
    worktree.guaranteedSize = 1_000_000
    #expect(try await executor.trash([worktree]).doneCount == 1)
    let history = try await executor.history()
    let files = history[0].entries.filter { $0.reason == .ignoredInWorktree }
    #expect(files.map(\.state) == [.unknown, .unknown])
    #expect(HistoryTotals(history).freed == 1_000_000 - files.reduce(0) { $0 + $1.guaranteedSize })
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
    var worktree = try repository.item()
    worktree.guaranteedSize = 1_000_000
    let line = try await executor.trash([worktree]).lines[0]
    #expect(try await HistoryTotals(executor.history()).freed == 0, "FR-513: nobody knows how much is left")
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

@Test func `FR-107 a worktree with a media library stays, for the library could not go back`() async throws {
    let repository = try Repository()
    try repository.run(repository.app, "config", "core.excludesFile", repository.fixture.root + "/ignore")
    try "*.photoslibrary\n".write(toFile: repository.fixture.root + "/ignore", atomically: true, encoding: .utf8)
    _ = try repository.fixture.item("Work/feat/Demo.photoslibrary/a")
    let result = try await repository.executor().trash([try repository.item()])
    #expect(result.lines.map(\.outcome) == [.failed(.protectedPlace)])
    #expect(repository.exists && repository.fixture.trashed.isEmpty)
    #expect(repository.fixture.text("Work/feat/.env") != nil)
}

@Test(arguments: [".config/feat", "Work/app/.git/hooks", "Documents/../.ssh/feat", "Library/LaunchAgents/feat"])
func `SAFE-020 a worktree does not come back into a protected place`(place: String) async throws {
    let repository = try Repository()
    do { _ = try await repository.executor().trash([try repository.item()]) }
    let folder = repository.fixture.home + "/" + place
    try repository.fixture.changeHistory("source_path='\(folder)' WHERE item_kind='worktree'")
    let executor = try repository.executor()
    let entries = try await executor.history()[0].entries.filter { $0.kind == .worktree }
    #expect(try await executor.restore(entries).lines.map(\.outcome) == [.skipped(.protectedPlace)])
    #expect((try? FileStatus(path: folder + "/.gitignore")) == nil)
}

// MARK: Programs of the repository and the network

extension Repository {
    fileprivate func program(_ name: String, _ script: String = "") throws -> String {
        let path = fixture.root + "/bin/" + name
        try FileManager.default.createDirectory(atPath: fixture.root + "/bin", withIntermediateDirectories: true)
        try "#!/bin/sh\ntouch '\(fixture.root)/\(name).mark'\n\(script)\n".write(
            toFile: path,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return path
    }

    fileprivate func hasRun(_ name: String) -> Bool { (try? FileStatus(path: fixture.root + "/\(name).mark")) != nil }

    fileprivate func attributes(_ text: String) throws {
        try text.write(toFile: app + "/.git/info/attributes", atomically: true, encoding: .utf8)
    }
}

@Test(arguments: ["filter.x.smudge", "filter.x.process", "includeIf.onbranch:feat.path"])
func `SAFE-019 undo does not start a program named by the repository`(setting: String) async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    let program = try repository.program("evil", "cat")
    try repository.attributes("* filter=x\n")
    let more = try repository.fixture.item("more", text: "[filter \"x\"]\n\tsmudge = \(program)\n").path
    try repository.run(repository.app, "config", setting, setting.hasPrefix("include") ? more : program)
    let result = try await executor.restore(executor.history()[0].entries.filter { $0.kind == .worktree })
    guard case .failed(.git(let message)) = result.lines[0].outcome else {
        Issue.record("\(result.lines[0].outcome)")
        return
    }
    #expect(message.contains(setting.lowercased()), "The user has to know what to look at")
    #expect(!repository.exists)
    #expect(!repository.hasRun("evil"))

    // The way that the app advises.
    try repository.run(repository.app, "worktree", "add", "-q", repository.feat, "feat")
    let files = try await executor.history().flatMap(\.entries).filter { $0.kind == .file && $0.state == .done }
    #expect(try await executor.restore(files).lines.map(\.outcome) == [.done])
    #expect(repository.fixture.text("Work/feat/.env") != nil)
}

@Test func `SAFE-019 cleaning does not start a program named by the repository`() async throws {
    let repository = try Repository()
    let program = try repository.program("evil", "cat")
    try repository.attributes("* filter=x\n")
    try repository.run(repository.app, "config", "filter.x.clean", program)
    let file = repository.feat + "/.gitignore"
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: file)
    let result = try await repository.executor().trash([try repository.item()])
    #expect(result.lines[0].outcome != .done)
    #expect(throws: Git.OwnPrograms.self) {
        try LiveMutator().removeWorktree(repository.feat, of: repository.app, git: repository.git)
    }
    #expect(repository.exists)
    #expect(!repository.hasRun("evil"))
}

/// Git 2.54 and later keep hooks in the settings too, and `core.hooksPath` does not turn them off.
@Test(arguments: [nil, "/Applications/Xcode.app/Contents/Developer/usr/bin/git"])
func `SAFE-019 hooks from the settings are off`(git: String?) async throws {
    let repository = try Repository(git: git)
    let program = try repository.program("hook")
    try repository.run(repository.app, "config", "hook.a=b.command", program)
    for event in ["post-checkout", "post-index-change", "reference-transaction"] {
        try repository.run(repository.app, "config", "--add", "hook.a=b.event", event)
    }
    let executor = try repository.executor()
    #expect(try await executor.trash([try repository.item()]).lines.map(\.outcome) == [.done])
    let back = try await executor.restore(executor.history()[0].entries)
    #expect(back.lines.map(\.outcome) == [.done, .done, .done])
    #expect(!repository.hasRun("hook"))
}

@Test func `PERF-008 undo does not download what a partial clone lacks`() async throws {
    let repository = try Repository()
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    let program = try repository.program("server", "exit 1")
    for (name, value) in [
        ("extensions.partialClone", "origin"), ("remote.origin.promisor", "true"),
        ("remote.origin.uploadpack", program), ("remote.origin.url", "https://user:TOKEN@example.com/app.git"),
    ] { try repository.run(repository.app, "config", name, value) }
    let blob = try repository.run(repository.app, "rev-parse", "HEAD:.gitignore").trimmingCharacters(in: .newlines)
    try FileManager.default.removeItem(atPath: "\(repository.app)/.git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))")
    let result = try await executor.restore(executor.history()[0].entries.filter { $0.kind == .worktree })
    guard case .failed(.git) = result.lines[0].outcome else {
        Issue.record("\(result.lines[0].outcome)")
        return
    }
    #expect(!repository.exists, "Nothing is left halfway")
    #expect(!repository.hasRun("server"))
    #expect(!String(decoding: try await executor.history().json(), as: UTF8.self).contains("TOKEN"))
}

/// Something on this Mac that waits for a connection.
private func listener() throws -> (descriptor: Int32, port: UInt16) {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let isReady = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(descriptor, $0, size) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &size) == 0
        }
    }
    try #require(isReady)
    return (descriptor, UInt16(bigEndian: address.sin_port))
}

@Test func `PERF-008 FR-109 Git LFS gives the file back and has no network`() async throws {
    let repository = try Repository()
    let (descriptor, port) = try listener()
    defer { close(descriptor) }
    let connect = "/usr/bin/nc -z -w 1 127.0.0.1 \(port)"
    #expect(try Command("/bin/sh").run(["-c", connect]).status == 0, "Without the sandbox it connects")

    // Stands for the real one: content for a pointer, and a try to reach the server.
    _ = try repository.program(
        "git-lfs",
        "\(connect) && touch '\(repository.fixture.root)/online.mark'\nsed s/pointer/content/"
    )
    var git = repository.git
    git.command.environment["PATH"] = repository.fixture.root + "/bin:/usr/bin:/bin"
    try repository.run(repository.app, "config", "filter.lfs.smudge", "git-lfs smudge -- %f")
    _ = try repository.fixture.item("Work/feat/big.bin", text: "pointer\n")
    try repository.run(repository.feat, "add", "big.bin")
    try repository.run(repository.feat, "commit", "-qm", "Big")
    try repository.attributes("*.bin filter=lfs\n")
    let commit = try repository.run(repository.feat, "rev-parse", "HEAD").trimmingCharacters(in: .newlines)
    try LiveMutator().addWorktree(
        repository.fixture.home + "/Work/new",
        of: repository.app,
        target: commit,
        isDetached: true,
        git: git
    )
    #expect(repository.fixture.text("Work/new/big.bin") == "content\n")
    #expect(repository.hasRun("git-lfs"))
    #expect(!repository.hasRun("online"))
}

@Test func `SAFE-019 a hook whose name is not text is refused`() async throws {
    let repository = try Repository(git: "/Applications/Xcode.app/Contents/Developer/usr/bin/git")
    let executor = try repository.executor()
    _ = try await executor.trash([try repository.item()])
    let program = try repository.program("hook")
    let settings = try FileHandle(forWritingTo: URL(filePath: repository.app + "/.git/config"))
    try settings.seekToEnd()
    try settings.write(contentsOf: Data("[hook \"x".utf8) + [0xFF])
    try settings.write(contentsOf: Data("\"]\n\tcommand = \(program)\n\tevent = post-checkout\n".utf8))
    try settings.close()
    let result = try await executor.restore(executor.history()[0].entries.filter { $0.kind == .worktree })
    guard case .failed(.git) = result.lines[0].outcome else {
        Issue.record("\(result.lines[0].outcome)")
        return
    }
    #expect(!repository.hasRun("hook"))
}

/// Asks a socket of this Mac, the way a filter asks the agent that keeps its key.
private func connect(_ path: String) -> String {
    "/usr/bin/perl -MIO::Socket::UNIX -e 'exit(IO::Socket::UNIX->new(Peer => shift) ? 0 : 1)' '\(path)'"
}

@Test func `SAFE-019 the user's own filter reaches a program on this Mac but not the network`() async throws {
    let repository = try Repository()
    // The path of a socket has to be short.
    let path = NSTemporaryDirectory() + "dustpan-" + UUID().uuidString.prefix(8)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    defer {
        close(descriptor)
        unlink(path)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    let isReady = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 && listen(descriptor, 8) == 0
        }
    }
    try #require(isReady)
    // The system looks up names of servers through a socket too.
    let names = connect("/var/run/mDNSResponder")
    #expect(try Command("/bin/sh").run(["-c", names]).status == 0, "Without the sandbox it connects")
    let program = try repository.program(
        "mine",
        "\(names) && touch '\(repository.fixture.root)/names.mark'\n\(connect(path)) || exit 1\ncat"
    )
    let settings = try repository.fixture.item("settings", text: "[filter \"mine\"]\n\tsmudge = \(program)\n").path
    var git = repository.git
    git.command.environment["GIT_CONFIG_GLOBAL"] = settings
    try repository.attributes("* filter=mine\n")
    let new = repository.fixture.home + "/Work/new"
    try LiveMutator().addWorktree(new, of: repository.app, target: "HEAD", isDetached: true, git: git)
    #expect(repository.hasRun("mine"))
    #expect(!repository.hasRun("names"))
}

/// Git takes a filter for optional unless told otherwise: it leaves the raw content and reports success.
@Test(arguments: ["filter.lfs.smudge", "filter.lfs.process"])
func `FR-109 PERF-008 undo fails when Git LFS lacks the content`(setting: String) async throws {
    let repository = try Repository()
    _ = try repository.program("git-lfs", "exit 1")
    var git = repository.git
    git.command.environment["PATH"] = repository.fixture.root + "/bin:/usr/bin:/bin"
    let isSmudge = setting.hasSuffix("smudge")
    try repository.run(
        repository.app,
        "config",
        setting,
        isSmudge ? "git-lfs smudge -- %f" : "git-lfs filter-process"
    )
    try repository.attributes(".gitignore filter=lfs\n")
    let new = repository.fixture.home + "/Work/new"
    #expect(throws: Command.Failure.self) {
        try LiveMutator().addWorktree(new, of: repository.app, target: "HEAD", isDetached: true, git: git)
    }
    #expect(repository.hasRun("git-lfs"))
    #expect((try? FileStatus(path: new)) == nil, "Nothing is left halfway")
}
