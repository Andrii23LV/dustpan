import DustpanModel
import Foundation

public struct FileStatus: Sendable {
    public var identity: FileIdentity
    public var isFolder: Bool
    public var isSymlink: Bool
    /// Neither a folder nor a symlink, a device or a pipe.
    public var isFile: Bool
    public var linkCount: Int
    /// The content is in iCloud only.
    public var isCloudOnly: Bool

    /// Describes the object itself: a symlink is not followed (SAFE-006).
    public init(path: String) throws(POSIXError) {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw .last }
        self.init(info)
    }

    /// Describes the open file, whatever its path leads to by now.
    package init(descriptor: Int32) throws(POSIXError) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw .last }
        self.init(info)
    }

    private init(_ info: stat) {
        identity = FileIdentity(
            volumeID: info.st_dev,
            fileID: info.st_ino,
            size: info.st_size,
            modifiedAt: Date(info.st_mtimespec)
        )
        isFolder = info.st_mode & S_IFMT == S_IFDIR
        isSymlink = info.st_mode & S_IFMT == S_IFLNK
        isFile = info.st_mode & S_IFMT == S_IFREG
        linkCount = Int(info.st_nlink)
        isCloudOnly = info.st_flags & UInt32(SF_DATALESS) != 0
    }
}

public enum ResolvedPath {
    /// Resolves symlinks and `..` in the parent folders and keeps the last component, which may itself be a symlink.
    public static func resolve(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard path.hasPrefix("/"), !["", "/", ".", ".."].contains(name) else { return nil }
        guard let parent = realpath((path as NSString).deletingLastPathComponent, nil) else { return nil }
        defer { free(parent) }
        return (String(cString: parent) as NSString).appendingPathComponent(name)
    }

    /// Resolves every symlink, the last component included.
    public static func follow(_ path: String) -> String? {
        guard let target = realpath(path, nil) else { return nil }
        defer { free(target) }
        return String(cString: target)
    }
}

extension ProtectedPlaces {
    /// The rules for this Mac. Also protects the app itself.
    /// - Parameter exclusions: as the user added them. A symlink and what it leads to are both protected.
    public static func current(
        home: String,
        allowed: [String] = [],
        exclusions: [String] = [],
        includesCloudDrive: Bool = false
    ) -> ProtectedPlaces {
        let paths = exclusions + [Bundle.main.bundlePath]
        let resolved = paths.flatMap { path in
            [path, ResolvedPath.resolve(path), ResolvedPath.follow(path)].compactMap(\.self)
        }
        return ProtectedPlaces(
            home: home,
            allowed: allowed,
            exclusions: resolved,
            includesCloudDrive: includesCloudDrive
        )
    }
}

/// Finds an object by its file ID, wherever it was moved on the same volume.
public struct FileLocator: Sendable {
    public let volumeUUID: String
    private let volume: fsid_t

    public init(volumeOf path: String) throws {
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw POSIXError.last }
        volume = info.f_fsid
        let values = try URL(filePath: path).resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuid = values.volumeUUIDString else { throw POSIXError(.ENODEV) }
        volumeUUID = uuid
    }

    public func path(of fileID: UInt64) -> String? {
        var volume = volume
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fsgetpath(&buffer, buffer.count, &volume, fileID) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

extension POSIXError {
    public static var last: POSIXError { POSIXError(Code(rawValue: errno) ?? .EIO) }
}

extension Date {
    init(_ time: timespec) {
        self.init(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }
}
