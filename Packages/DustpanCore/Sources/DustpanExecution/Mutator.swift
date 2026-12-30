import DustpanModel
import Foundation

/// The only operations that change the user's files. Internal, so no other module can call them (SAFE-001).
protocol Mutator: Sendable {
    /// - Returns: the new path, or `nil` when nothing was moved (dry run).
    func trash(_ path: String) throws -> String?
    /// Fails with `EEXIST` when something is already at `destination` (SAFE-017).
    func move(_ source: String, to destination: String) throws
    func createFolder(_ path: String) throws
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
}

extension Problem {
    init(_ error: any Error) {
        if let problem = error as? Problem {
            self = problem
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
