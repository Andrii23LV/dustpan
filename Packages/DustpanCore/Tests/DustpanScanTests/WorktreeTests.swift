import DustpanModel
import Foundation
import Testing

@testable import DustpanScan
@testable import DustpanSystem

@Test func `FR-100 a clean, pushed and old worktree can be removed`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    let finding = try await fixture.worktree()
    #expect(finding.blockers == [])
    #expect(finding.name == "app / feat")
    #expect(finding.reason == .worktreeInactive(days: 100))
    #expect(finding.size > 0)
    #expect(!finding.isPreselected)
}

@Test func `FR-101 every reason is shown, not only the first one`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.write("Work/feat/new.txt")
    try fixture.write("Work/feat/a.txt", "changed")
    try fixture.run("Work/feat", "commit", "-q", "--allow-empty", "-m", "Local")
    try fixture.run("Work/app", "worktree", "lock", fixture.home + "/Work/feat")
    let finding = try await fixture.worktree()
    #expect(finding.blockers == [.changedFiles(2), .unpushedCommits(1), .locked])
}

@Test func `FR-100 changes hidden from git status block`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.run("Work/feat", "update-index", "--assume-unchanged", "a.txt")
    try fixture.write("Work/feat/a.txt", "my local settings")
    #expect(try await fixture.worktree().blockers == [.hiddenChanges(1)])
    try fixture.run("Work/feat", "update-index", "--no-assume-unchanged", "a.txt")
    try fixture.write("Work/feat/a.txt")
    try fixture.run("Work/feat", "update-index", "--skip-worktree", "a.txt")
    #expect(try await fixture.worktree().blockers == [.hiddenChanges(1)])
}

@Test func `FR-100 a repository without a remote blocks`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.run("Work/app", "remote", "remove", "origin")
    #expect(try await fixture.worktree().blockers == [.noRemote])
}

@Test func `FR-100 a detached commit that is on the remote is fine`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.run("Work/feat", "checkout", "-q", "--detach")
    let finding = try await fixture.worktree()
    #expect(finding.blockers == [])
    #expect(finding.worktree?.branch == nil)
}

@Test func `FR-100 submodules block`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.write("Work/feat/.gitmodules", "")
    try fixture.run("Work/feat", "add", ".gitmodules")
    try fixture.run("Work/feat", "commit", "-qm", "Submodule")
    try fixture.run("Work/feat", "push", "-q", "origin", "feat")
    #expect(try await fixture.worktree().blockers == [.submodules])
}

@Test(arguments: ["MERGE_HEAD", "rebase-merge", "CHERRY_PICK_HEAD", "BISECT_LOG"])
func `FR-100 an unfinished operation blocks`(name: String) async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    let commit = try fixture.run("Work/feat", "rev-parse", "HEAD")
    try fixture.write("Work/app/.git/worktrees/feat/" + name, commit)
    #expect(try await fixture.worktree().blockers.contains(.unfinishedOperation))
}

@Test func `FR-100 a program that works in the folder blocks`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    let processes = RunningProcesses(uses: [(fixture.home + "/Work/feat/src", "node")])
    #expect(try await fixture.worktree(processes: processes).blockers == [.inUse(by: "node")])
    let neighbour = RunningProcesses(uses: [(fixture.home + "/Work/feature", "node")])
    #expect(try await fixture.worktree(processes: neighbour).blockers == [])
}

@Test func `FR-100 recent activity blocks`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    #expect(try await fixture.worktree(threshold: 200).blockers == [.active(days: 100)])
    // A new ignored file that cannot be made again is a sign of work; new node_modules are not.
    try fixture.write("Work/feat/node_modules/a/index.js", date: .now)
    #expect(try await fixture.worktree().blockers == [])
    try fixture.write("Work/feat/.env", "A=1", date: .now.addingTimeInterval(-6.5 * 86_400))
    #expect(try await fixture.worktree().blockers == [.active(days: 6)])
}

@Test func `SAFE-015 a worktree without a known date is not suggested`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    // Git answers with the log of the branch when HEAD has none.
    for log in ["worktrees/feat/logs/HEAD", "logs/refs/heads/feat"] {
        try FileManager.default.removeItem(atPath: fixture.home + "/Work/app/.git/" + log)
    }
    #expect(try await fixture.worktree().blockers == [.unknownActivity])
}

@Test func `SAFE-016 a worktree or repository inside an ignored folder blocks the outer one`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.write("Work/feat/vendor/lib/.git/HEAD", "ref: refs/heads/main")
    #expect(try await fixture.worktree().blockers == [.nestedRepository])

    let second = try Fixture()
    try second.repositoryWithWorktree()
    let inner = second.home + "/Work/feat/vendor/inner"
    try second.run("Work/app", "worktree", "add", "-q", "-b", "inner", inner)
    #expect(try await second.worktree().blockers.contains(.nestedRepository))
}

@Test func `FR-106 ignored files that do not come back are listed`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    for path in [".env", "dist/app.js", "node_modules/a/index.js", "packages/b/node_modules/c.js"] {
        try fixture.write("Work/feat/" + path)
    }
    try fixture.write("Work/feat/packages/b/keep.txt")
    try fixture.run("Work/feat", "add", ".")
    try fixture.run("Work/feat", "commit", "-qm", "Package")
    try fixture.run("Work/feat", "push", "-q", "origin", "feat")
    let finding = try await fixture.worktree()
    #expect(finding.blockers == [])
    #expect(finding.worktree?.ignoredFiles.sorted() == [".env", "dist"])
}

@Test func `FR-104 a commit that is in the main branch is reported as merged`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    #expect(try await fixture.worktree().worktree?.mergedInto == nil, "Unknown is not said")
    try fixture.run("Work/app", "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
    #expect(try await fixture.worktree().worktree?.mergedInto == "origin/main")
}

@Test func `FR-102 FR-105 the main worktree is not an item, a missing one is only information`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    #expect(await fixture.scan().map(\.name) == ["app / feat"])
    try FileManager.default.removeItem(atPath: fixture.home + "/Work/feat")
    #expect(await fixture.scan().map(\.blockers) == [[.folderMissing]])
}

@Test func `SAFE-004 the same rules decide right before the action`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    let item = try await fixture.worktree().items[0]
    #expect(await fixture.scanner().isStillValid(item))
    try fixture.write("Work/feat/new.txt")
    #expect(await !fixture.scanner().isStillValid(item))
    var main = item
    main.path = fixture.home + "/Work/app"
    #expect(await !fixture.scanner().isStillValid(main), "The main worktree is never removed")
}

@Test func `PERF-008 git never downloads the missing part of a partial clone`() async throws {
    let fixture = try Fixture()
    try fixture.repositoryWithWorktree()
    try fixture.run("remote.git", "config", "uploadpack.allowFilter", "true")
    let from = "file://" + fixture.home + "/remote.git"
    try fixture.run("", "clone", "-q", "--filter=tree:0", "--no-checkout", from, "Work/part")
    let part = fixture.home + "/Work/part"
    let before = try fixture.run("Work/part", "count-objects", "-v")
    #expect(throws: Command.Failure.self) { try fixture.git.lastCommit(in: part, touching: "a.txt") }
    #expect(throws: Command.Failure.self) { try fixture.git.status(of: part) }
    #expect(try fixture.git.lastCommit(in: part) != nil)
    #expect(try fixture.run("Work/part", "count-objects", "-v") == before)
}
