import DustpanModel
import DustpanSystem
import Foundation

/// The last sign that someone worked on a project (FR-113, FR-114).
struct Activity {
    private(set) var date: Date?
    /// A commit subject or a file name.
    private(set) var source: String?

    /// Folders of AI tools change without any work on the project.
    private static let tools: Set = [".claude", ".cursor", ".codex", ".superpowers"]
    private static let generated: Set = ["node_modules", ".next", ".turbo", ".cache", ".git"]

    mutating func note(_ date: Date?, _ source: String) {
        guard let date, date > self.date ?? .distantPast else { return }
        self.date = date
        self.source = source
    }

    init() {}

    init(ofProject folder: String, git: Git?) throws {
        if let git, let top = try git.topFolder(of: folder), try folder == top || !git.isIgnored(folder, in: top) {
            if let commit = try git.lastCommit(in: folder, touching: ".") { note(commit.date, commit.subject) }
            for file in try git.files(in: folder) {
                let parts = file.split(separator: "/").map(String.init)
                guard Self.tools.isDisjoint(with: parts), !parts.contains("node_modules") else { continue }
                // A deleted file has no date.
                note((try? FileStatus(path: folder + "/" + file))?.identity.modifiedAt, file)
            }
            return
        }
        let volume = try FileStatus(path: folder).identity.volumeID
        var pending = [folder]
        while let current = pending.popLast() {
            try Task.checkCancellation()
            _ = try FolderEntry.forEach(in: current, volume: volume) { entry in
                guard !Self.tools.contains(entry.name), !Self.generated.contains(entry.name) else { return }
                let path = current + "/" + entry.name
                if entry.kind == .folder { pending.append(path) }
                if entry.kind == .file { note(entry.modifiedAt, String(path.dropFirst(folder.count + 1))) }
            }
        }
    }

    /// Blocks when it is too recent, and when nothing proves that it is old (SAFE-015).
    func check(threshold: Int, now: Date) -> (days: Int, blocker: Blocker?) {
        guard let days = Age.days(since: date, now: now) else { return (0, .unknownActivity) }
        return (days, days < threshold ? .active(days: days) : nil)
    }
}
