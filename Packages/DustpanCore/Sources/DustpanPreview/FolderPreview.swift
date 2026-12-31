import DustpanModel
import DustpanSystem
import Foundation

/// What is right inside a folder, the largest first (PRV-030). Nothing in it is opened.
public struct FolderContents: Hashable, Sendable {
    /// Why the size is not the whole truth.
    public enum Note: Sendable { case cloudOnly, unreadable, otherVolume }

    public struct Entry: Hashable, Sendable, Identifiable {
        public var id: String { path }
        public var path: String
        public var isFolder: Bool
        public var note: Note?
        public var size: Int64
        /// In a folder with everything below it, `nil` for the rest.
        public var fileCount: Int?

        public var name: String { (path as NSString).lastPathComponent }

        public init(path: String, isFolder: Bool, note: Note? = nil, size: Int64, fileCount: Int? = nil) {
            self.path = path
            self.isFolder = isFolder
            self.note = note
            self.size = size
            self.fileCount = fileCount
        }
    }

    public var entries: [Entry]
    /// What did not fit into the list.
    public var more: Int
    public var fileCount: Int
    /// `false` when something could not be read, also in what did not fit.
    public var isComplete: Bool

    public init(entries: [Entry], more: Int = 0, fileCount: Int = 0, isComplete: Bool = true) {
        self.isComplete = isComplete
        self.entries = entries
        self.more = more
        self.fileCount = fileCount
    }
}

/// Something that is a folder on the disk: a worktree and an app too.
public protocol FolderSource: PreviewSource {
    var path: String { get }
    var identity: FileIdentity { get }
}

extension FolderSource {
    /// The preview is always fresh, so a changed date is no obstacle: Finder changes it just by opening the folder.
    public var obstacle: PreviewContent.Obstacle? {
        do {
            let status = try FileStatus(path: path)
            guard status.identity.fileID == identity.fileID, status.identity.volumeID == identity.volumeID else {
                return .changed
            }
            // Listing it could download it.
            return status.isCloudOnly ? .cloudOnly : nil
        } catch {
            return PreviewContent.Obstacle(error)
        }
    }

}

public struct FolderPreview: FolderSource {
    public let path: String
    public let identity: FileIdentity
    var limit = 100

    public init(path: String, identity: FileIdentity) {
        self.path = path
        self.identity = identity
    }

    public func preview(isRevealed: Bool) async -> PreviewContent {
        if let obstacle { return .unavailable(obstacle) }
        do {
            var entries: [FolderContents.Entry] = []
            for (entry, isPackage) in try FolderEntry.list(path) {
                entries.append(await measured(entry, isPackage: isPackage))
                try Task.checkCancellation()
            }
            entries.sort { $0.size == $1.size ? $0.name < $1.name : $0.size > $1.size }
            return .folder(
                FolderContents(
                    entries: Array(entries.prefix(limit)),
                    more: max(0, entries.count - limit),
                    fileCount: entries.reduce(0) { $0 + ($1.fileCount ?? ($1.isFolder ? 0 : 1)) },
                    isComplete: !entries.contains { $0.note == .unreadable }
                )
            )
        } catch {
            return .unavailable(PreviewContent.Obstacle(error))
        }
    }

    private func measured(_ entry: FolderEntry, isPackage: Bool) async -> FolderContents.Entry {
        let path = path + "/" + entry.name
        var line = FolderContents.Entry(path: path, isFolder: entry.kind == .folder && !isPackage, size: entry.size)
        guard !entry.isCloudOnly else {
            line.note = .cloudOnly
            return line
        }
        guard !entry.isUnreadable else {
            line.note = .unreadable
            return line
        }
        guard entry.kind == .folder else { return line }
        // Measured on its own, a mounted disk would look like a part of the folder (SAFE-007).
        let volume = try? FileStatus(path: path).identity.volumeID
        guard volume == nil || volume == identity.volumeID else {
            line.note = .otherVolume
            line.size = 0
            return line
        }
        guard volume != nil, let usage = try? await DiskUsage.measure(path) else {
            line.note = .unreadable
            return line
        }
        line.size = usage.size
        line.fileCount = usage.fileCount
        if usage.unreadable > 0 { line.note = .unreadable }
        return line
    }
}
