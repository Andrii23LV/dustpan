import DustpanModel
import DustpanSystem
import Foundation

/// Walks a folder with projects once and notes what the scanner may look at.
struct ProjectFinder {
    /// Folders with `.git` inside: repositories and worktrees.
    var repositories: [String] = []
    var nodeModules: [String] = []
    /// `.next`, `.turbo` and `.cache/webpack` (FR-120).
    var buildOutput: [String] = []
    var unreadable: [String] = []

    private static let skipped: Set = [".git", ".venv", "venv", "__pycache__"]

    /// - Parameter report: the folder it is in and the done part of the work. Nobody knows how many folders there are,
    ///   so every folder shares its part equally between its subfolders.
    init(in root: String, places: ProtectedPlaces, report: (String, Double) -> Void = { _, _ in }) throws {
        guard !places.contains(root + "/x") else { return }
        let volume = try FileStatus(path: root).identity.volumeID
        var pending = [(path: root, part: 1.0)]
        var (done, reported) = (0.0, 0.0)
        while let (folder, part) = pending.popLast() {
            var subfolders: [String] = []
            try Task.checkCancellation()
            do {
                _ = try FolderEntry.forEach(in: folder, volume: volume) { entry in
                    let path = folder + "/" + entry.name
                    if entry.name == ".git" { repositories.append(folder) }
                    // A symlink is not a folder here, so linked node_modules are left alone.
                    guard entry.kind == .folder, !entry.isCloudOnly, !Self.skipped.contains(entry.name),
                        !places.contains(path)
                    else { return }
                    switch entry.name {
                    case "node_modules": nodeModules.append(path)
                    case ".next", ".turbo": buildOutput.append(path)
                    case ".cache":
                        let webpack = path + "/webpack"
                        if (try? FileStatus(path: webpack))?.isFolder == true { buildOutput.append(webpack) }
                    default:
                        // node_modules inside a built app belong to the app (SAFE-008).
                        if !FolderEntry.isPackage(path) { subfolders.append(path) }
                    }
                }
            } catch is POSIXError {
                unreadable.append(folder)
            }
            pending += subfolders.map { ($0, part / Double(subfolders.count)) }
            if subfolders.isEmpty { done += part }
            if done - reported >= 0.01 {
                reported = done
                report(folder, min(1, done))
            }
        }
    }
}

/// The project a `node_modules` or build folder belongs to (FR-110).
struct Project: Hashable {
    var folder: String
    var hasLockfile: Bool

    private static let lockfiles = [
        "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb",
    ]

    /// The nearest folder up with `package.json` and a lockfile, not above the repository.
    init(owning path: String) {
        func has(_ name: String, _ folder: String) -> Bool { (try? FileStatus(path: folder + "/" + name)) != nil }
        var folder = (path as NSString).deletingLastPathComponent
        if folder.hasSuffix("/.cache") { folder = (folder as NSString).deletingLastPathComponent }
        var fallback = folder
        var hasPackage = false
        while folder.count > 1 {
            if has("package.json", folder) {
                if Self.lockfiles.contains(where: { has($0, folder) }) {
                    self.folder = folder
                    hasLockfile = true
                    return
                }
                if !hasPackage { fallback = folder }
                hasPackage = true
            }
            if has(".git", folder) { break }
            folder = (folder as NSString).deletingLastPathComponent
        }
        self.folder = fallback
        hasLockfile = false
    }
}
