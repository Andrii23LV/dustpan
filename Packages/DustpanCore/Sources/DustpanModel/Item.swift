import Foundation

public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case file, folder, app, nodeModules, cache, worktree
    case dockerImage, dockerContainer, dockerVolume, dockerCache
}

/// Why the app suggested the item. Data only: the app turns it into text.
public enum Reason: Codable, Hashable, Sendable {
    case projectInactive(days: Int)
    case notOpened(days: Int)
    case worktreeInactive(days: Int)
    case cache(Cache)
    /// Git does not track the file and it cannot be made again, so it goes to the Trash with its worktree (FR-106).
    case ignoredInWorktree
    /// No container needs it, or the container is stopped (FR-202, FR-204).
    case unusedInDocker
    /// Nobody knows when the file was opened last (FR-300).
    case added(days: Int)
    case unchanged(days: Int)
    /// - Parameter isCertain: `false` when only the names match (FR-306).
    case installer(app: String, isCertain: Bool)
    /// - Parameter of: the copy that stays (FR-304).
    case duplicate(of: String)
    case notLaunched(days: Int)
    case launchUnknown
    /// Belongs to an app that goes too (FR-430).
    case leftover(bundleID: String, app: String)
    /// - Parameter rule: `nil` when the type of the file decided.
    case sorted(rule: String?)
}

/// Something the user can remove, exactly as it was when the scanner saw it.
public struct Item: Identifiable, Hashable, Codable, Sendable {
    public var id: String { path }
    public var kind: ItemKind
    public var path: String
    public var size: Int64
    /// Space that comes back for certain: blocks that no other file shares.
    public var guaranteedSize: Int64
    public var identity: FileIdentity
    public var reason: Reason

    public var name: String { (path as NSString).lastPathComponent }

    public init(
        kind: ItemKind,
        path: String,
        size: Int64,
        guaranteedSize: Int64,
        identity: FileIdentity,
        reason: Reason
    ) {
        self.kind = kind
        self.path = path
        self.size = size
        self.guaranteedSize = guaranteedSize
        self.identity = identity
        self.reason = reason
    }
}

public enum Age {
    /// `nil` when the date is unknown or in the future: neither proves that something is old (SAFE-015).
    public static func days(since date: Date?, now: Date) -> Int? {
        guard let date, date <= now else { return nil }
        return Int(now.timeIntervalSince(date) / 86_400)
    }
}
