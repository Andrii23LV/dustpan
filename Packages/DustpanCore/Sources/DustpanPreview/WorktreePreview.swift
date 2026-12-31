import DustpanModel
import DustpanSystem
import Foundation

/// What was done in a worktree and what git does not keep (PRV-031).
public struct WorktreeContents: Hashable, Sendable {
    public struct Commit: Hashable, Sendable, Identifiable {
        public var id: String
        public var date: Date
        public var subject: String
    }

    /// The newest first.
    public var commits: [Commit]
    /// Relative to the worktree. A folder ends with a slash.
    public var ignored: [String]
    /// What did not fit into the list.
    public var more: Int
}

public struct WorktreePreview: FolderSource {
    public let path: String
    public let identity: FileIdentity
    let worktree: Finding.Worktree
    var git = Git.installed
    var limit = 100

    public init(path: String, identity: FileIdentity, worktree: Finding.Worktree) {
        self.path = path
        self.identity = identity
        self.worktree = worktree
    }

    public func preview(isRevealed: Bool) async -> PreviewContent {
        if let obstacle { return .unavailable(obstacle) }
        do {
            guard let git else { return .unavailable(.noPreview) }
            let commits = try git.commits(of: path, limit: 5)
            // Another branch since the scan: the facts next to this list would be about the old one.
            guard commits.first?.id == worktree.commit, try git.branch(of: path) == worktree.branch else {
                return .unavailable(.changed)
            }
            let ignored = try git.status(of: path).ignored.sorted()
            return .worktree(
                WorktreeContents(
                    commits: commits.map { .init(id: $0.id, date: $0.date, subject: $0.subject) },
                    ignored: Array(ignored.prefix(limit)),
                    more: max(0, ignored.count - limit)
                )
            )
        } catch {
            return .unavailable(PreviewContent.Obstacle(error))
        }
    }
}
