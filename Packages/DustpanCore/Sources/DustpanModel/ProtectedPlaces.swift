import Foundation

/// Places the app never touches (spec, section 4). Works as an allowlist: an unknown place is protected.
public struct ProtectedPlaces: Sendable {
    private let home: [String]
    private let allowed: [[String]]
    private var exclusions: [[String]]
    private var includesCloudDrive: Bool

    /// - Parameters:
    ///   - home: resolved path of the home folder.
    ///   - allowed: caches inside hidden folders and `Library` that may be cleaned, relative to `home`.
    ///   - exclusions: absolute paths with symlinks resolved. `current` does that for paths from the user.
    public init(home: String, allowed: [String] = [], exclusions: [String] = [], includesCloudDrive: Bool = false) {
        self.home = Self.parts(home)
        self.allowed = allowed.map(Self.parts)
        self.exclusions = exclusions.map {
            Self.withoutDataVolume(Self.parts($0))
        }
        self.includesCloudDrive = includesCloudDrive
    }

    /// Without what the user chooses in Settings: that says what may be removed, not where it may come back.
    public var forRestore: ProtectedPlaces {
        var places = self
        places.exclusions = []
        places.includesCloudDrive = true
        return places
    }

    /// `path` must be absolute with symlinks in its parent folders already resolved.
    public func contains(_ path: String) -> Bool {
        let path = Self.isPlain(path) ? Self.parts(path) : []
        guard !path.isEmpty else { return true }
        if exclusions.contains(where: { path.starts(with: $0) || $0.starts(with: path) }) { return true }
        if path.contains(where: { $0 == ".git" || Self.isMediaLibrary($0) }) { return true }

        guard path.starts(with: home), path.count > home.count else {
            // An app, also in a folder of its own, but nothing inside an app. Utilities belong to macOS.
            guard path.count >= 2, path[0] == "applications", path[1] != "utilities" else { return true }
            return path.firstIndex { $0.hasSuffix(".app") } != path.count - 1
        }
        let inside = Array(path.dropFirst(home.count))
        if Self.never.contains(where: { inside.starts(with: $0) || $0.starts(with: inside) }) { return true }
        if inside.count == 1, Self.standardFolders.contains(inside[0]) { return true }
        if allowed.contains(where: { inside.starts(with: $0) }) { return false }
        if Self.isLeftover(inside) { return false }
        if inside[0] == "library" {
            return !(includesCloudDrive && inside.count > 3 && inside[1] == "mobile documents")
        }
        return inside[0].hasPrefix(".")
    }

    /// Where even the map of the space does not look, although it removes nothing (SPC-004).
    public func isPrivate(_ path: String) -> Bool {
        let path = Self.isPlain(path) ? Self.withoutDataVolume(Self.parts(path)) : []
        guard !path.isEmpty, !exclusions.contains(where: { path.starts(with: $0) }) else { return true }
        if path.contains(where: Self.isMediaLibrary) { return true }
        guard path.starts(with: home) else { return false }
        let inside = Array(path.dropFirst(home.count))
        if (Self.never + Self.personal).contains(where: { inside.starts(with: $0) }) { return true }
        if !includesCloudDrive, inside.starts(with: ["library", "mobile documents"]) { return true }
        return inside.count > 2 && inside[0] == "library" && inside[1] == "containers"
            && inside[2].hasPrefix("com.apple.")
    }

    /// Folders in Library where apps keep things under their bundle ID (FR-430).
    public static let leftoverFolders = [
        "Application Support", "Caches", "Preferences", "Logs", "Saved Application State", "HTTPStorages", "WebKit",
        "Containers",
    ]

    /// Something named with a bundle ID, directly in one of these folders. Nothing of Apple.
    private static func isLeftover(_ inside: [String]) -> Bool {
        guard inside.count == 3, inside[0] == "library", leftovers.contains(inside[1]) else { return false }
        return inside[2].split(separator: ".").count >= 3 && !inside[2].hasPrefix("com.apple.")
    }

    private static let leftovers = Set(leftoverFolders.map { $0.lowercased() })

    /// Photos, Music and TV libraries are protected wherever they are.
    public static func isMediaLibrary(_ name: String) -> Bool {
        mediaLibraries.contains((name as NSString).pathExtension.lowercased())
    }

    private static let never: [[String]] = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Group Containers",
        "Movies/TV", "Music/Music", "Music/iTunes",
    ].map(parts)

    private static let personal: [[String]] = [
        ".ssh", ".gnupg", "Library/Safari", "Library/Cookies", "Library/Calendars", "Library/Reminders",
        "Library/Accounts", "Library/IdentityServices", "Library/HomeKit", "Library/Photos", "Library/Suggestions",
        "Library/PersonalizationPortrait", "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB", "Library/CloudStorage",
    ].map(parts)

    /// The folders themselves. What is inside may be suggested.
    private static let standardFolders: Set = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public",
    ]

    private static let mediaLibraries: Set = [
        "photoslibrary", "photolibrary", "migratedphotolibrary", "aplibrary", "musiclibrary", "tvlibrary", "itlp",
    ]

    private static let dataVolume = parts("/System/Volumes/Data")

    /// The same folder has this second path on every Mac.
    private static func withoutDataVolume(_ path: [String]) -> [String] {
        let inside = path.dropFirst(path.starts(with: dataVolume) ? dataVolume.count : 0)
        // The volume itself stays what it is.
        return inside.isEmpty ? path : Array(inside)
    }

    /// The default file system ignores letter case and Unicode composition, so the comparison does too.
    /// It also takes "ß" for "ss" and a ligature for its letters, which `lowercased` does not.
    private static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map { name in
            if name.utf8.allSatisfy({ $0 < 0x80 }) { return name.lowercased() }
            return name.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        }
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

    /// Wider than `matches`: the content is hidden until the user asks for it (PRV-SAFE-004).
    /// A Keynote presentation has the extension `.key` too, and only its content tells it apart.
    public static func hidesContent(_ name: String) -> Bool {
        let name = name.lowercased()
        return matches(name)
            || [".netrc", ".npmrc", ".pypirc", ".pgpass", ".htpasswd"].contains(name)
            || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "credentials", "secrets", "client_secret"]
                .contains { name.hasPrefix($0) }
            || name.contains("service-account") && name.hasSuffix(".json")
            || hiddenTypes.contains((name as NSString).pathExtension)
    }

    private static let hiddenTypes: Set = [
        "p8", "pfx", "cer", "crt", "der", "keystore", "ppk", "kdbx", "ovpn", "asc", "gpg",
    ]
}
