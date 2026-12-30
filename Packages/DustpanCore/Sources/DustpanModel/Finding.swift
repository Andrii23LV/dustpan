import Foundation

/// Why an item cannot be removed now. Data only: the app turns it into text.
public enum Blocker: Hashable, Codable, Sendable {
    // Worktree
    case changedFiles(Int)
    /// Changes git was told to ignore (`assume-unchanged`, `skip-worktree`). Git itself would delete them silently.
    case hiddenChanges(Int)
    case unpushedCommits(Int)
    case noRemote
    case locked
    case submodules
    case nestedRepository
    case unfinishedOperation
    case folderMissing
    // Project
    case noLockfile
    case trackedByGit
    // Shared
    case active(days: Int)
    /// No date proves that it is old (SAFE-015).
    case unknownActivity
    case inUse(by: String)
    case cloudOnly
    case unreadable
}

/// One row on the screen: something to remove, or something that looks like it but must stay.
public struct Finding: Identifiable, Hashable, Codable, Sendable {
    public struct Worktree: Hashable, Codable, Sendable {
        public var repository: String
        /// `nil` for a detached HEAD.
        public var branch: String?
        public var commit: String
        public var lastFetch: Date?
        /// The main branch of the remote, when it already contains the commit (FR-104).
        public var mergedInto: String?
        /// Files that go to the Trash first, relative to the worktree (FR-106).
        public var ignoredFiles: [String]

        public init(
            repository: String,
            branch: String?,
            commit: String,
            lastFetch: Date? = nil,
            mergedInto: String? = nil,
            ignoredFiles: [String] = []
        ) {
            self.repository = repository
            self.branch = branch
            self.commit = commit
            self.lastFetch = lastFetch
            self.mergedInto = mergedInto
            self.ignoredFiles = ignoredFiles
        }
    }

    /// The path of the first item at the time of the scan. Stays the same when some of the items are gone.
    public let id: String
    /// "repository / branch", "project / node_modules"; empty for caches, which the app names itself.
    public var name: String
    /// More than one only for the node_modules folders of a monorepo (FR-110).
    public var items: [Item]
    public var blockers: [Blocker]
    /// The commit subject or the file that was the last sign of activity (FR-115).
    public var lastActivity: String?
    /// `.next/standalone`: a build someone may be running (FR-122).
    public var hasLocalDeploy: Bool
    public var worktree: Worktree?

    public init(
        name: String,
        items: [Item],
        blockers: [Blocker] = [],
        lastActivity: String? = nil,
        hasLocalDeploy: Bool = false,
        worktree: Worktree? = nil
    ) {
        id = items[0].path
        self.name = name
        self.items = items
        self.blockers = blockers
        self.lastActivity = lastActivity
        self.hasLocalDeploy = hasLocalDeploy
        self.worktree = worktree
    }

    public var kind: ItemKind { items[0].kind }
    public var reason: Reason { items[0].reason }
    public var size: Int64 { items.reduce(0) { $0 + $1.size } }
    public var guaranteedSize: Int64 { items.reduce(0) { $0 + $1.guaranteedSize } }
    public var canBeRemoved: Bool { blockers.isEmpty }

    /// Only things that come back by themselves (SAFE-010).
    public var isPreselected: Bool {
        guard canBeRemoved else { return false }
        return switch (kind, reason) {
        case (.nodeModules, _): true
        case (.cache, .cache(let cache)): cache.restoresItself
        case (.cache, .projectInactive): !hasLocalDeploy
        default: false
        }
    }
}

extension [Finding] {
    /// Without findings that lie inside other findings of the list: they go together with the outer one (FR-003).
    public var withoutNested: [Finding] {
        let folders = Set(map(\.id))
        return filter { finding in
            !finding.items.allSatisfy { item in
                var parent = (item.path as NSString).deletingLastPathComponent
                while parent.count > 1 {
                    if folders.contains(parent) { return true }
                    parent = (parent as NSString).deletingLastPathComponent
                }
                return false
            }
        }
    }
}

public struct Thresholds: Hashable, Codable, Sendable {
    public var files = 90
    public var projects = 30
    public var worktrees = 14

    public init() {}
}
