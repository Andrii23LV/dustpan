import DustpanModel
import Foundation
import Testing

@testable import DustpanScan
@testable import DustpanSystem

/// A temporary home folder with real git repositories. The user's git settings are not read.
final class Fixture: Sendable {
    let home: String
    let git: Git
    static let old = Date.now.addingTimeInterval(-100 * 86_400)

    init() throws {
        let url = URL.temporaryDirectory.appending(path: "dustpan-scan-\(UUID().uuidString)/home")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        home = try #require(ResolvedPath.follow(url.path))
        let date = "\(Int(Self.old.timeIntervalSince1970)) +0000"
        git = Git(
            executable: try #require(Git.installed).command.executable,
            environment: [
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
                "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date,
                "HOME": home,
            ]
        )
    }

    deinit { try? FileManager.default.removeItem(atPath: (home as NSString).deletingLastPathComponent) }

    @discardableResult
    func run(_ folder: String, _ arguments: String...) throws -> String {
        // A git left in the background would make the folder look like it is in use.
        let settings = ["-c", "init.defaultBranch=main", "-c", "maintenance.auto=false"]
        let result = try git.command.run(["-C", home + "/" + folder] + settings + arguments)
        return String(decoding: result.output, as: UTF8.self)
    }

    /// Files are old unless said otherwise.
    func write(_ path: String, _ text: String = "text", date: Date = old) throws {
        let file = home + "/" + path
        let parent = (file as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
        if date == Self.old { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: parent) }
    }

    func age(_ path: String) throws {
        try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: home + "/" + path)
    }

    /// Work/app with a remote, pushed, and `Work/feat` as a clean old worktree on branch `feat`.
    func repositoryWithWorktree() throws {
        try write("Work/app/.gitignore", "node_modules\n.env\ndist\nvendor\n")
        try write("Work/app/a.txt")
        try run("", "init", "-q", "--bare", "remote.git")
        try run("Work/app", "init", "-q")
        try run("Work/app", "add", ".")
        try run("Work/app", "commit", "-qm", "First")
        try run("Work/app", "remote", "add", "origin", home + "/remote.git")
        try run("Work/app", "push", "-q", "origin", "main")
        try run("Work/app", "worktree", "add", "-q", "-b", "feat", home + "/Work/feat")
        try run("Work/app", "push", "-q", "origin", "feat")
    }

    func worktree(processes: RunningProcesses = RunningProcesses(uses: []), threshold: Int = 14) async throws
        -> Finding
    {
        let all = try git.worktrees(of: home + "/Work/app")
        let record = try #require(all.first { $0.path == home + "/Work/feat" })
        let rules = WorktreeRules(git: git, threshold: threshold, processes: processes)
        return try await rules.finding(for: record, all: all)
    }

    func scanner(home: String? = nil, exclusions: [String] = []) -> DevelopmentScanner {
        let home = home ?? self.home
        let places = ProtectedPlaces.current(
            home: home,
            allowed: Cache.allCases.map(\.path),
            exclusions: exclusions
        )
        return DevelopmentScanner(
            ScanSettings(
                home: home,
                projectFolders: [home + "/Work"],
                thresholds: Thresholds(),
                places: places
            ),
            git: git
        )
    }

    func scan(exclusions: [String] = []) async -> [Finding] {
        var findings: [Finding] = []
        for await case .finding(let finding) in scanner(exclusions: exclusions).scan() { findings.append(finding) }
        return findings.sorted { $0.id < $1.id }
    }
}
