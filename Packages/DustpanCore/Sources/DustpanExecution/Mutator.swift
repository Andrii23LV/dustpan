import DustpanModel
import DustpanSystem
import Foundation

/// The only operations that change the user's files. Internal, so no other module can call them (SAFE-001).
protocol Mutator: Sendable {
    /// - Returns: the new path, or `nil` when nothing was moved (dry run).
    func trash(_ path: String) throws -> String?
    /// Fails with `EEXIST` when something is already at `destination` (SAFE-017).
    func move(_ source: String, to destination: String) throws
    func createFolder(_ path: String) throws
    /// Without `--force`: git refuses when something changed in the meantime (FR-107). The branch stays (FR-108).
    /// - Returns: `false` when nothing was done (dry run).
    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool
    /// - Parameter target: a branch, or a commit for a detached HEAD.
    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws
}

extension Mutator {
    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool {
        // Without the setting git deletes new files silently when the user has hidden them from "git status".
        // The limit is only for a git that hangs: stopping it halfway would leave a broken worktree.
        _ = try git.command.run(
            ["-c", "status.showUntrackedFiles=normal"]
                + Git.arguments(in: repository, ["worktree", "remove", "--", path]),
            timeout: 3600
        )
        return true
    }

    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws {
        let mode = isDetached ? ["--detach"] : []
        _ = try git.command.run(
            Git.arguments(in: repository, ["worktree", "add"] + mode + ["--", path, target]),
            timeout: 600
        )
    }
}

struct LiveMutator: Mutator {
    func trash(_ path: String) throws -> String? {
        var result: NSURL?
        // Without the hint a symlink to a folder gets a trailing slash, which means the folder itself.
        let url = URL(filePath: path, directoryHint: .notDirectory)
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        guard let result = result?.path else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    func move(_ source: String, to destination: String) throws {
        guard renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func createFolder(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
}

/// Shows what would happen and leaves the disk alone (SAFE-014).
struct DryRunMutator: Mutator {
    func trash(_ path: String) throws -> String? { nil }
    func move(_ source: String, to destination: String) throws {}
    func createFolder(_ path: String) throws {}
    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool { false }
    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws {}
}

extension Problem {
    init(_ error: any Error) {
        if let problem = error as? Problem {
            self = problem
            return
        }
        if let failure = error as? Command.Failure {
            self = .git(failure.message.trimmingCharacters(in: .whitespacesAndNewlines))
            return
        }
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)),
            (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileReadNoPermissionError):
            self = .noPermission
        case (NSPOSIXErrorDomain, Int(ENOENT)), (NSCocoaErrorDomain, NSFileNoSuchFileError),
            (NSCocoaErrorDomain, NSFileReadNoSuchFileError):
            self = .missing
        case (NSPOSIXErrorDomain, Int(EEXIST)): self = .placeTaken
        default: self = .system(code: error.code, domain: error.domain)
        }
    }
}
