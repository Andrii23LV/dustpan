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

    public struct Ignored: Hashable, Sendable, Identifiable {
        public var id: String { path }
        /// Relative to the worktree.
        public var path: String
        public var isFolder: Bool
        /// It cannot be made again, so it goes to the Trash with the worktree (FR-106).
        public var goesToTrash: Bool
    }

    /// The newest first.
    public var commits: [Commit]
    /// First what goes to the Trash.
    public var ignored: [Ignored]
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
            // Fresh, like right before the action: a new file since the scan may be the only copy.
            let all = try git.status(of: path).ignored
            let kept = Set(Finding.Worktree.filesToKeep(all))
            let ignored = all.map { name in
                let path = name.hasSuffix("/") ? String(name.dropLast()) : name
                return WorktreeContents.Ignored(path: path, isFolder: path != name, goesToTrash: kept.contains(path))
            }.sorted { $0.goesToTrash == $1.goesToTrash ? $0.path < $1.path : $0.goesToTrash }
            return .worktree(
                WorktreeContents(
                    commits: commits.map { .init(id: $0.id, date: $0.date, subject: $0.subject) },
                    ignored: Array(ignored.prefix(limit)),
                    more: max(0, ignored.count - limit)
                )
            )
        } catch is Git.OwnPrograms {
            return .unavailable(.noPreview)
        } catch {
            return .unavailable(PreviewContent.Obstacle(error))
        }
    }
}
