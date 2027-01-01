import Darwin
import Foundation

/// The folder with the files of the app itself: the history and the last results of the scans.
/// They hold names and places of the user's files, so nobody else may read them (SAFE-024).
public struct OwnFiles: Sendable {
    let folder: String

    public init(folder: String) { self.folder = folder }

    /// Also for a folder and files that are there already.
    public func prepare() throws {
        try FileManager.default.createDirectory(
            atPath: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        Self.restrict(folder)
        // It protects everything inside, so without this nothing may be written.
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
            info.st_mode & 0o077 == 0
        else {
            throw POSIXError(.EPERM)
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) { Self.restrict(folder + "/" + name) }
    }

    public func save(_ data: Data, as name: String) throws {
        try prepare()
        let path = folder + "/" + name
        try data.write(to: URL(filePath: path), options: .atomic)
        Self.restrict(path)
    }

    /// What the settings show: the bytes of this history and of the saved results.
    public func sizes(database: String) -> (history: Int64, results: Int64) {
        var sizes = (history: Int64(0), results: Int64(0))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            var info = stat()
            guard lstat(folder + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if name.hasPrefix(database) { sizes.history += info.st_size }
            if name.hasPrefix("last-") { sizes.results += info.st_size }
        }
        return sizes
    }

    /// Not the history itself: it is open.
    func eraseResults() throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder)
        where name.hasPrefix("last-") && name.hasSuffix(".json") {
            guard unlink(folder + "/" + name) == 0 || errno == ENOENT else { throw POSIXError.last }
        }
    }

    /// Takes the rights of others away and gives none to the owner. A link is left alone.
    static func restrict(_ path: String) {
        // A list of rights from Finder counts on top of the usual ones.
        if let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(list))
            if let empty = acl_init(0) {
                acl_set_link_np(path, ACL_TYPE_EXTENDED, empty)
                acl_free(UnsafeMutableRawPointer(empty))
            }
        }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & 0o077 != 0 else { return }
        fchmodat(AT_FDCWD, path, info.st_mode & 0o700, AT_SYMLINK_NOFOLLOW)
    }
}
