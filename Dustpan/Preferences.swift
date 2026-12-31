import DustpanModel
import Foundation
import Synchronization

nonisolated struct Preferences: Equatable, Sendable {
    /// The version the user agreed to, and when. Kept only on this Mac (TERMS-003).
    var acceptedTerms = 0
    var acceptedTermsAt: Date?
    var hasAcceptedTerms: Bool { acceptedTerms >= TermsDocument.version }
    /// `nil` until the user has finished the first screen (FR-606).
    var projectFolders: [String]?
    /// Paths the app never touches, as the user added them.
    var exclusions: [String] = []
    var thresholds = Thresholds()
    var includesCloudDrive = false
    /// The first one that fits wins (FR-324).
    var sortRules: [SortRule] = []

    /// Existing folders where developers usually keep projects.
    static func suggestedFolders(home: String) -> [String] {
        ["Work", "Projects", "Developer", "Code", "Documents/Work"]
            .map { home + "/" + $0 }
            .filter { path in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            }
    }
}

/// Shared with the executor, which asks for the exclusions right before every action.
nonisolated final class PreferencesStore: Sendable {
    private let value: Mutex<Preferences>
    private let isSaved: Bool

    /// - Parameter preferences: for the demo and tests; nothing is saved then.
    init(_ preferences: Preferences? = nil) {
        isSaved = preferences == nil
        value = Mutex(preferences ?? Self.load(from: .standard))
    }

    var current: Preferences {
        get { value.withLock(\.self) }
        set {
            value.withLock { $0 = newValue }
            if isSaved { Self.save(newValue, to: .standard) }
        }
    }

    /// Every section keeps a copy for its screen. A change in one of them reaches the others at once.
    @MainActor private var observers: [(Preferences) -> Void] = []
    @MainActor func observe(_ observer: @escaping (Preferences) -> Void) { observers.append(observer) }

    @MainActor func publish(_ preferences: Preferences) {
        guard current != preferences else { return }
        current = preferences
        for observer in observers { observer(preferences) }
    }

    static func load(from defaults: UserDefaults) -> Preferences {
        var preferences = Preferences()
        preferences.acceptedTerms = defaults.integer(forKey: "acceptedTerms")
        preferences.acceptedTermsAt = defaults.object(forKey: "acceptedTermsAt") as? Date
        preferences.projectFolders = defaults.stringArray(forKey: "projectFolders")
        preferences.exclusions = defaults.stringArray(forKey: "exclusions") ?? []
        preferences.includesCloudDrive = defaults.bool(forKey: "includesCloudDrive")
        preferences.sortRules =
            defaults.data(forKey: "sortRules").flatMap { try? JSONDecoder().decode([SortRule].self, from: $0) } ?? []
        if let days = defaults.object(forKey: "fileDays") as? Int { preferences.thresholds.files = max(1, days) }
        if let days = defaults.object(forKey: "projectDays") as? Int { preferences.thresholds.projects = max(1, days) }
        if let days = defaults.object(forKey: "worktreeDays") as? Int {
            preferences.thresholds.worktrees = max(1, days)
        }
        return preferences
    }

    static func save(_ preferences: Preferences, to defaults: UserDefaults) {
        defaults.set(preferences.acceptedTerms, forKey: "acceptedTerms")
        defaults.set(preferences.acceptedTermsAt, forKey: "acceptedTermsAt")
        defaults.set(preferences.projectFolders, forKey: "projectFolders")
        defaults.set(preferences.exclusions, forKey: "exclusions")
        defaults.set(preferences.includesCloudDrive, forKey: "includesCloudDrive")
        defaults.set(try? JSONEncoder().encode(preferences.sortRules), forKey: "sortRules")
        defaults.set(preferences.thresholds.files, forKey: "fileDays")
        defaults.set(preferences.thresholds.projects, forKey: "projectDays")
        defaults.set(preferences.thresholds.worktrees, forKey: "worktreeDays")
    }
}
