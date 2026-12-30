/// Why an item stayed where it was. Data only: the app turns it into text.
public enum Problem: Error, Codable, Hashable, Sendable {
    case protectedPlace
    case secretFile
    case cloudOnly
    /// Another object is at the path now, or its content changed after the scan.
    case changed
    /// The reason for the suggestion no longer holds.
    case reasonExpired
    case missing
    case noPermission
    /// Something else is at the original place now.
    case placeTaken
    case notInTrash
    /// The app stopped before the action.
    case interrupted
    case system(code: Int, domain: String)
    /// Another git repository or worktree is inside (SAFE-016).
    case containsRepository
    /// The commit is no longer in the repository, so the worktree cannot be made again.
    case commitMissing
    case repositoryMissing
    /// The worktree has to be back first.
    case worktreeNotRestored
    case git(String)
    /// Git removed the worktree but could not delete some files. They are still in its folder.
    case leftovers
    /// A container started to use it after the scan.
    case inUse
    case docker(String)
    /// Docker took some tags off the image and then stopped.
    case tagsRemoved([String], message: String)
}

public enum Outcome: Hashable, Sendable {
    case done
    /// Dry run: the action was shown, the disk was not touched.
    case shown
    case skipped(Problem)
    case failed(Problem)
    /// The app cannot tell whether the action happened.
    case unknown
}
