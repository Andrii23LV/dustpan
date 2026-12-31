import DustpanModel
import Foundation
import Testing

@testable import DustpanScan
@testable import DustpanSystem

/// Work/shop: a pushed-or-not repository with a lockfile and node_modules.
private func project(_ fixture: Fixture, _ name: String = "shop", git: Bool = true) throws {
    try fixture.write("Work/\(name)/package.json", "{}")
    try fixture.write("Work/\(name)/package-lock.json", "{}")
    try fixture.write("Work/\(name)/src/index.ts")
    try fixture.write("Work/\(name)/.gitignore", "node_modules\n.next\n.turbo\n")
    if git {
        try fixture.run("Work/\(name)", "init", "-q")
        try fixture.run("Work/\(name)", "add", ".")
        try fixture.run("Work/\(name)", "commit", "-qm", "First")
    }
    try fixture.write("Work/\(name)/node_modules/a/index.js", date: .now)
}

@Test func `FR-110 a monorepo with three packages is one item`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    for name in ["a", "b", "c"] {
        try fixture.write("Work/shop/packages/\(name)/package.json", "{}")
        try fixture.write("Work/shop/packages/\(name)/node_modules/x.js")
    }
    let findings = await fixture.scan()
    #expect(findings.map(\.name) == ["shop / node_modules"])
    #expect(findings[0].items.count == 4)
    #expect(findings[0].reason == .projectInactive(days: 100))
    #expect(findings[0].isPreselected)
}

@Test func `FR-111 a project without a lockfile is blocked`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    try FileManager.default.removeItem(atPath: fixture.home + "/Work/shop/package-lock.json")
    let finding = try #require(await fixture.scan().first)
    #expect(finding.blockers == [.noLockfile])
    #expect(!finding.isPreselected)
}

@Test func `FR-110 a lockfile above the repository does not count`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    try fixture.write("Work/package.json", "{}")
    try fixture.write("Work/yarn.lock", "")
    try FileManager.default.removeItem(atPath: fixture.home + "/Work/shop/package-lock.json")
    #expect(await fixture.scan().first?.blockers == [.noLockfile])
}

@Test func `FR-112 node_modules kept in git are blocked`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    try fixture.run("Work/shop", "add", "-f", "node_modules")
    #expect(await fixture.scan().first?.blockers == [.trackedByGit])
}

@Test func `FR-113 work on the project counts, settings of AI tools do not`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    try fixture.write("Work/shop/.claude/settings.local.json", date: .now)
    #expect(await fixture.scan().count == 1)
    try fixture.write("Work/shop/src/index.ts", "new", date: .now)
    #expect(await fixture.scan().isEmpty)
}

@Test func `FR-114 a project outside git is judged by its files`() async throws {
    let fixture = try Fixture()
    try project(fixture, git: false)
    let finding = try #require(await fixture.scan().first)
    #expect(finding.blockers == [])
    #expect(finding.lastActivity != nil)
    try fixture.write("Work/shop/src/new.ts", date: .now)
    #expect(await fixture.scan().isEmpty)
}

@Test func `SAFE-015 a project without any date is not suggested`() async throws {
    let fixture = try Fixture()
    try fixture.write("Work/empty/node_modules/a.js")
    let finding = try #require(await fixture.scan().first)
    #expect(finding.blockers.contains(.unknownActivity))
    try fixture.write("Work/empty/future.txt", date: .now.addingTimeInterval(86_400))
    #expect(await fixture.scan().first?.blockers.contains(.unknownActivity) == true)
}

@Test func `SAFE-006 linked node_modules are left alone`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    let modules = fixture.home + "/Work/shop/node_modules"
    try FileManager.default.moveItem(atPath: modules, toPath: fixture.home + "/modules")
    #expect(symlink(fixture.home + "/modules", modules) == 0)
    #expect(await fixture.scan().isEmpty)
}

@Test func `FR-120 FR-122 build output is suggested when git ignores it`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    try FileManager.default.removeItem(atPath: fixture.home + "/Work/shop/node_modules")
    try fixture.write("Work/shop/.next/cache/a.js", date: .now)
    try fixture.write("Work/shop/.turbo/a.log", date: .now)
    try fixture.write("Work/shop/dist/a.js")
    let findings = await fixture.scan()
    #expect(findings.map(\.name) == ["shop / .next", "shop / .turbo"])
    #expect(findings.map(\.isPreselected) == [true, true])
    try fixture.write("Work/shop/.next/standalone/server.js")
    #expect(await fixture.scan().first?.hasLocalDeploy == true)
}

@Test(arguments: Cache.allCases)
func `SAFE-010 FR-130 every cache is found and preselected only when it restores itself`(
    cache: Cache
) async throws {
    let fixture = try Fixture()
    try fixture.write(cache.path + "/file", String(repeating: "x", count: 5000))
    let findings = await fixture.scan()
    #expect(findings.map(\.reason) == [.cache(cache)])
    #expect(findings.first?.isPreselected == (cache != .torch && cache != .rembg))
    let item = try #require(findings.first).items[0]
    #expect(await fixture.scanner().isStillValid(item))
}

@Test func `FR-132 a cache that is not on the disk is not shown`() async throws {
    let fixture = try Fixture()
    #expect(await fixture.scan().isEmpty)
}

@Test func `FR-131 a cache with an open file is blocked`() async throws {
    let fixture = try Fixture()
    try fixture.write(Cache.npm.path + "/file", "x")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/tail")
    process.arguments = ["-f", fixture.home + "/" + Cache.npm.path + "/file"]
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    try await Task.sleep(for: .milliseconds(300))
    #expect(await fixture.scan().first?.blockers == [.inUse(by: "tail")])
}

@Test func `SAFE-005 excluded and hidden places are not scanned`() async throws {
    let fixture = try Fixture()
    try project(fixture)
    #expect(await fixture.scan(exclusions: [fixture.home + "/Work/shop/node_modules"]).isEmpty)
    #expect(await fixture.scan(exclusions: [fixture.home + "/Work"]).isEmpty)
    #expect(await fixture.scan().count == 1)
}

@Test func `FR-003 nested findings count once`() {
    func finding(_ path: String) -> Finding {
        let identity = FileIdentity(volumeID: 0, fileID: 0, size: 0, modifiedAt: .now)
        return Finding(
            name: path,
            items: [
                Item(
                    kind: .folder,
                    path: path,
                    size: 1,
                    guaranteedSize: 1,
                    identity: identity,
                    reason: .notOpened(days: 1)
                )
            ]
        )
    }
    let list = ["/w/feat", "/w/feat/node_modules", "/w/feature", "/w/app/node_modules"].map(finding)
    #expect(list.withoutNested.map(\.id) == ["/w/feat", "/w/feature", "/w/app/node_modules"])
}

@Test func `FR-004 PERF-006 a scan stops soon`() async throws {
    let fixture = try Fixture()
    for index in 0..<30 { try project(fixture, "p\(index)", git: false) }
    var times: [Duration] = []
    // The tests next to this one keep the threads busy, so the quickest try tells about the scan itself.
    for _ in 0..<3 {
        let task = Task { await fixture.scan() }
        try await Task.sleep(for: .milliseconds(20))
        times.append(
            await ContinuousClock().measure {
                task.cancel()
                _ = await task.value
            }
        )
    }
    #expect(try #require(times.min()) < .milliseconds(200))
}

@Test func `SAFE-008 node_modules of a built app are not offered`() async throws {
    let fixture = try Fixture()
    for file in ["package.json", "package-lock.json", "node_modules/a/i.js"] { try fixture.write("Work/app/" + file) }
    try fixture.write("Work/app/dist/My.app/Contents/Resources/node_modules/b/i.js")
    let findings = await fixture.scan()
    #expect(findings.flatMap(\.items).map(\.path) == [fixture.home + "/Work/app/node_modules"])
}

@Test func `SAFE-016 node_modules with a repository inside stay`() async throws {
    let fixture = try Fixture()
    for file in ["package.json", "package-lock.json", "node_modules/a/.git/HEAD"] {
        try fixture.write("Work/app/" + file)
    }
    let finding = try #require(await fixture.scan().first)
    #expect(finding.blockers == [.nestedRepository])
    #expect(!finding.isPreselected)
}

@Test func `FR-601 what could not be checked is reported`() async throws {
    let fixture = try Fixture()
    for file in ["package.json", "package-lock.json", "node_modules/a/i.js"] { try fixture.write("Work/app/" + file) }
    // Git may track node_modules here, but it cannot be asked.
    try fixture.write("Work/app/.git", "gitdir: /nowhere")
    // Nothing is known about the commits of a branch without any.
    try fixture.write("Work/other/a.txt")
    try fixture.run("Work/other", "init", "-q")
    try fixture.run("Work/other", "add", ".")
    try fixture.run("Work/other", "commit", "-qm", "First")
    try fixture.run("Work/other", "remote", "add", "origin", "/nowhere")
    try fixture.run("Work/other", "worktree", "add", "-q", "--orphan", "-b", "empty", fixture.home + "/Work/empty")
    var unreadable: Set<String> = []
    var findings: [Finding] = []
    for await event in fixture.scanner().scan() {
        if case .unreadable(let path) = event { unreadable.insert(path) }
        if case .finding(let finding) = event { findings.append(finding) }
    }
    #expect(unreadable == [fixture.home + "/Work/app", fixture.home + "/Work/empty"])
    #expect(findings.isEmpty)
}

@Test func `FR-130 a cache behind a linked folder can be cleaned`() async throws {
    let fixture = try Fixture()
    try fixture.write("dotfiles/cache/uv/a")
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/.cache",
        withDestinationPath: fixture.home + "/dotfiles/cache"
    )
    let finding = try #require(await fixture.scan().first)
    #expect(finding.id == fixture.home + "/dotfiles/cache/uv")
    #expect(await fixture.scanner().isStillValid(finding.items[0]))
}

@Test func `FR-004 the progress grows up to everything there is`() async throws {
    let fixture = try Fixture()
    for index in 0..<5 { try project(fixture, "p\(index)", git: false) }
    let settings = ScanSettings(
        home: fixture.home,
        projectFolders: [fixture.home + "/Work"],
        thresholds: Thresholds(),
        places: .current(home: fixture.home)
    )
    var steps: [Double] = []
    for await case .progress(let part) in DevelopmentScanner(settings).scan() { steps.append(part) }
    #expect(steps == steps.sorted())
    #expect(steps.count { $0 > 0.16 && $0 < 0.35 } >= 4, "The search for projects moves too")
    #expect(steps.count { $0 > 0.36 } == 5)
    #expect(abs((steps.last ?? 0) - 1) < 0.001)
}
