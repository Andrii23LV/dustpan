import Foundation

/// Places the app never touches (spec, section 4). Works as an allowlist: an unknown place is protected.
public struct ProtectedPlaces: Sendable {
    private let home: [String]
    private let allowed: [[String]]
    private let exclusions: [[String]]
    private let includesCloudDrive: Bool

    /// - Parameters:
    ///   - home: resolved path of the home folder.
    ///   - allowed: caches inside hidden folders and `Library` that may be cleaned, relative to `home`.
    ///   - exclusions: absolute paths with symlinks resolved. `current` does that for paths from the user.
    public init(home: String, allowed: [String] = [], exclusions: [String] = [], includesCloudDrive: Bool = false) {
        self.home = Self.parts(home)
        self.allowed = allowed.map(Self.parts)
        self.exclusions = exclusions.map(Self.parts)
        self.includesCloudDrive = includesCloudDrive
    }

    /// `path` must be absolute with symlinks in its parent folders already resolved.
    public func contains(_ path: String) -> Bool {
        let path = Self.isPlain(path) ? Self.parts(path) : []
        guard !path.isEmpty else { return true }
        if exclusions.contains(where: { path.starts(with: $0) || $0.starts(with: path) }) { return true }
        if path.contains(where: Self.isMediaLibrary) { return true }

        guard path.starts(with: home), path.count > home.count else {
            return !(path.count == 2 && path[0] == "applications" && path[1].hasSuffix(".app"))
        }
        let inside = Array(path.dropFirst(home.count))
        if Self.never.contains(where: { inside.starts(with: $0) || $0.starts(with: inside) }) { return true }
        if inside.count == 1, Self.standardFolders.contains(inside[0]) { return true }
        if allowed.contains(where: { inside.starts(with: $0) }) { return false }
        if inside[0] == "library" {
            return !(includesCloudDrive && inside.count > 3 && inside[1] == "mobile documents")
        }
        return inside[0].hasPrefix(".")
    }

    /// Photos, Music and TV libraries are protected wherever they are.
    public static func isMediaLibrary(_ name: String) -> Bool {
        mediaLibraries.contains((name as NSString).pathExtension.lowercased())
    }

    private static let never: [[String]] = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Group Containers",
        "Movies/TV", "Music/Music", "Music/iTunes",
    ].map(parts)

    /// The folders themselves. What is inside may be suggested.
    private static let standardFolders: Set = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public",
    ]

    private static let mediaLibraries: Set = [
        "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary", "tvlibrary", "itlp",
    ]

    /// The default file system ignores letter case and Unicode composition, so the comparison does too.
    private static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }

    private static func isPlain(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }
}

public enum SecretFile {
    /// Never suggested on their own (SAFE-018).
    public static func matches(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix(".env") || [".pem", ".key", ".p12", ".jks"].contains { name.hasSuffix($0) }
    }
}
