import DustpanModel
import DustpanSystem
import Foundation

/// Decides whether a linked worktree can be removed (FR-100).
package struct WorktreeRules {
    package var git: Git
    package var threshold: Int
    package var now = Date.now
    package var processes: RunningProcesses

    package init(git: Git, threshold: Int, now: Date = .now, processes: RunningProcesses) {
        self.git = git
        self.threshold = threshold
        self.now = now
        self.processes = processes
    }

    /// Ignored folders and files that come back by themselves. Everything else goes to the Trash: when in doubt, keep.
    private static let recoverable: Set = [
        "node_modules", ".next", ".turbo", ".cache", "__pycache__", ".venv", "venv", "coverage", ".DS_Store",
    ]

    /// Ignored files that would be lost with the worktree (FR-106).
    package static func filesToKeep(_ ignored: [String]) -> [String] {
        ignored.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter { !recoverable.contains(($0 as NSString).lastPathComponent) }
    }

    /// - Parameters:
    ///   - all: every worktree of the repository, the main one first.
    ///   - measuring: `false` right before the action, when the size no longer matters.
    package func finding(for record: Git.WorktreeRecord, all: [Git.WorktreeRecord], measuring: Bool = true) async throws
        -> Finding
    {
        let path = record.path
        let repository = all[0].path
        var worktree = Finding.Worktree(repository: repository, branch: record.branch, commit: record.commit)
        var project = (repository as NSString).lastPathComponent
        // A bare repository is often "project/.git" or "project.git".
        if project == ".git" || project == ".bare" {
            project = ((repository as NSString).deletingLastPathComponent as NSString).lastPathComponent
        }
        let name = "\(project) / \(record.branch ?? String(record.commit.prefix(7)))"
        guard let status = try? FileStatus(path: path), status.isFolder else {
            let nothing = FileIdentity(volumeID: 0, fileID: 0, size: 0, modifiedAt: .distantPast)
            return Finding(
                name: name,
                items: [
                    Item(
                        kind: .worktree,
                        path: path,
                        size: 0,
                        guaranteedSize: 0,
                        identity: nothing,
                        reason: .worktreeInactive(days: 0)
                    )
                ],
                blockers: [.folderMissing],
                worktree: worktree
            )
        }

        var blockers: [Blocker] = []
        let state = try git.status(of: path)
        if state.changed > 0 { blockers.append(.changedFiles(state.changed)) }
        let hidden = try git.hiddenFiles(of: path)
        if hidden > 0 { blockers.append(.hiddenChanges(hidden)) }
        switch try git.unpushedCommits(of: path) {
        case nil: blockers.append(.noRemote)
        case 0?: break
        case let count?: blockers.append(.unpushedCommits(count))
        }
        if record.isLocked { blockers.append(.locked) }
        let gitFolder = try git.gitFolder(of: path)
        func exists(_ path: String) -> Bool { (try? FileStatus(path: path)) != nil }
        if exists(path + "/.gitmodules") || exists(gitFolder + "/modules") { blockers.append(.submodules) }
        let unfinished = [
            "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer",
        ]
        if unfinished.contains(where: { exists(gitFolder + "/" + $0) }) { blockers.append(.unfinishedOperation) }
        if let user = processes.user(of: path) { blockers.append(.inUse(by: user)) }
        blockers += try nestedBlockers(path, others: all.map(\.path))

        worktree.ignoredFiles = Self.filesToKeep(state.ignored)
        var activity = Activity()
        if let commit = try git.lastCommit(in: path) { activity.note(commit.date, commit.subject) }
        // Without a reflog nothing tells when someone last worked here.
        if let moved = try git.lastHeadMove(of: path) {
            activity.note(moved, activity.source ?? "")
            for file in worktree.ignoredFiles {
                activity.note(try await DiskUsage.measure(path + "/" + file).latestChange, file)
            }
        } else {
            activity = Activity()
        }
        let age = activity.check(threshold: threshold, now: now)
        if let blocker = age.blocker { blockers.append(blocker) }

        var size: Int64 = 0
        var guaranteed: Int64 = 0
        if measuring {
            let usage = try await DiskUsage.measure(path)
            (size, guaranteed) = (usage.size, usage.guaranteedSize)
            worktree.mergedInto = try git.mainBranchWithHead(of: path)
            worktree.lastFetch = try? FileStatus(path: git.commonFolder(of: path) + "/FETCH_HEAD").identity.modifiedAt
        }
        return Finding(
            name: name,
            items: [
                Item(
                    kind: .worktree,
                    path: path,
                    size: size,
                    guaranteedSize: guaranteed,
                    identity: status.identity,
                    reason: .worktreeInactive(days: age.days)
                )
            ],
            blockers: blockers,
            lastActivity: activity.source,
            worktree: worktree
        )
    }

    /// Git removes a worktree inside an ignored folder together with the outer one and reports success (SAFE-016).
    private func nestedBlockers(_ path: String, others: [String]) throws -> [Blocker] {
        if others.contains(where: { $0.hasPrefix(path + "/") }) { return [.nestedRepository] }
        do {
            for (entry, _) in try FolderEntry.list(path) where entry.kind == .folder && entry.name != ".git" {
                if entry.isCloudOnly { return [.cloudOnly] }
                if try FolderEntry.contains(in: path + "/" + entry.name, where: { $0.name == ".git" }) {
                    return [.nestedRepository]
                }
            }
            return []
        } catch Problem.cloudOnly {
            return [.cloudOnly]
        } catch is Problem {
            return [.unreadable]
        } catch is POSIXError {
            return [.unreadable]
        }
    }
}
