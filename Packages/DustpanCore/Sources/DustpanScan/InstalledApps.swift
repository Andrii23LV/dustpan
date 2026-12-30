import DustpanModel
import DustpanSystem
import Foundation

/// The user's apps, without those of Apple and without this one (FR-402, FR-403).
struct InstalledApps {
    struct App {
        var path: String
        var bundleID: String?
        /// Excluded by the user, for example. Never suggested, but its settings are in use.
        var isProtected = false
        var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    }

    private(set) var apps: [App] = []
    private(set) var unreadable: [String] = []

    /// - Parameter folders: looked through with the folders inside, but never inside an app.
    init(in folders: [String], places: ProtectedPlaces) {
        var pending = folders
        while let folder = pending.popLast() {
            let entries: [(entry: FolderEntry, isPackage: Bool)]
            do {
                entries = try FolderEntry.list(folder)
            } catch {
                // Many people have no Applications folder of their own.
                if (try? FileStatus(path: folder)) != nil { unreadable.append(folder) }
                continue
            }
            for (entry, isPackage) in entries where entry.kind == .folder && !entry.name.hasPrefix(".") {
                let path = folder + "/" + entry.name
                guard entry.name.lowercased().hasSuffix(".app") else {
                    if !isPackage, !entry.isCloudOnly { pending.append(path) }
                    continue
                }
                let bundleID = Bundle(path: path)?.bundleIdentifier
                guard bundleID?.lowercased().hasPrefix("com.apple.") != true else { continue }
                apps.append(App(path: path, bundleID: bundleID, isProtected: places.contains(path)))
            }
        }
        apps.sort { $0.path < $1.path }
    }

    /// The app that a disk image with this name installs: "Docker.dmg", "Figma-125.4-arm64.dmg".
    /// The image is never opened, so this is only likely.
    func matching(diskImage name: String) -> App? {
        let words = Self.words((name as NSString).deletingPathExtension)
        return apps.first { app in
            let own = Self.words(app.name).joined()
            guard own.count >= 3 else { return false }
            // The app's name, then only versions, platforms and the like.
            return (1...max(1, words.count)).contains { count in
                words.prefix(count).joined() == own
                    && words.dropFirst(count).allSatisfy { Self.noise.contains($0) || $0.contains(where: \.isNumber) }
            }
        }
    }

    private static let noise: Set = [
        "mac", "macos", "osx", "darwin", "arm", "apple", "silicon", "intel", "universal", "installer", "install",
        "setup", "latest", "stable", "release", "v", "x", "for", "desktop", "beta",
    ]

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
