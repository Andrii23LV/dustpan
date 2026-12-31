import DustpanModel
import DustpanSystem
import Foundation

/// The only operations that change the user's files. Internal, so no other module can call them (SAFE-001).
protocol Mutator: Sendable {
    /// - Returns: the new path, or `nil` when nothing was moved (dry run).
    func trash(_ path: String) throws -> String?
    /// Fails with `EEXIST` when something is already at `destination` (SAFE-017),
    /// and with `ELOOP` when a folder on either path is a symlink by now (SAFE-021).
    func move(_ source: String, to destination: String) throws
    func createFolder(_ path: String) throws
    /// Without `--force`: git refuses when something changed in the meantime (FR-107). The branch stays (FR-108).
    /// - Returns: `false` when nothing was done (dry run).
    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool
    /// - Parameter target: a branch, or a commit for a detached HEAD.
    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws
    /// Without `--force`: Docker refuses when a container needs the object (FR-209).
    /// - Parameter reference: a tag, digest, ID or name; not used for the cache.
    /// - Returns: `false` when nothing was done (dry run).
    func removeDocker(_ kind: DockerItem.Kind, _ reference: String, context: String, docker: Docker) throws -> Bool
}

extension Mutator {
    func removeDocker(_ kind: DockerItem.Kind, _ reference: String, context: String, docker: Docker) throws -> Bool {
        let reference = kind == .buildCache ? reference : try Docker.checked([reference])[0]
        let arguments =
            switch kind {
            // Layers that Docker would remove along with it were never shown to the user.
            case .image: ["image", "rm", "--no-prune", reference]
            case .container: ["container", "rm", reference]
            case .volume: ["volume", "rm", reference]
            // Here "--force" only means "do not ask in the terminal". The builder has the name of the context.
            case .buildCache:
                ["builder", "prune", "--builder", context, "--force", "--filter", "until=\(Docker.cacheAge * 24)h"]
            }
        _ = try docker.ask(context, arguments, timeout: 600)
        return true
    }

    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool {
        // Without the setting git deletes new files silently when the user has hidden them from "git status".
        // The limit is only for a git that hangs: stopping it halfway would leave a broken worktree.
        try git.run(
            in: repository,
            worktree: path,
            ["-c", "status.showUntrackedFiles=normal", "worktree", "remove", "--", path],
            timeout: 3600
        )
        return true
    }

    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws {
        let mode = isDetached ? ["--detach"] : []
        try git.run(in: repository, ["worktree", "add"] + mode + ["--", path, target], timeout: 600)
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
        guard renamex_np(source, destination, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func createFolder(_ path: String) throws {
        var existing = path
        var missing: [String] = []
        while (try? FileStatus(path: existing)) == nil, existing.count > 1 {
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        // Step by step inside the open folder: its path may lead elsewhere a moment later (SAFE-021).
        var folder = open(existing, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { throw POSIXError.last }
        defer { close(folder) }
        for name in missing {
            guard mkdirat(folder, name, 0o777) == 0 || errno == EEXIST else { throw POSIXError.last }
            let next = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw POSIXError.last }
            close(folder)
            folder = next
        }
    }
}

/// Shows what would happen and leaves the disk alone (SAFE-014).
struct DryRunMutator: Mutator {
    func trash(_ path: String) throws -> String? { nil }
    func move(_ source: String, to destination: String) throws {}
    func createFolder(_ path: String) throws {}
    func removeWorktree(_ path: String, of repository: String, git: Git) throws -> Bool { false }
    func addWorktree(_ path: String, of repository: String, target: String, isDetached: Bool, git: Git) throws {}
    func removeDocker(_ kind: DockerItem.Kind, _ reference: String, context: String, docker: Docker) throws -> Bool {
        false
    }
}

extension Problem {
    init(_ error: any Error) {
        if let problem = error as? Problem {
            self = problem
            return
        }
        if let own = error as? Git.OwnPrograms {
            self = .git("programs named in its settings: " + own.settings.joined(separator: ", "))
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
        case (NSPOSIXErrorDomain, Int(ELOOP)): self = .changed
        default: self = .system(code: error.code, domain: error.domain)
        }
    }
}
