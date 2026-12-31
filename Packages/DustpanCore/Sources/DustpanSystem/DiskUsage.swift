import DustpanModel
import Foundation

/// How much space an object takes, without keeping its file list in memory (PERF-002).
public struct DiskUsage: Sendable {
    public private(set) var size: Int64 = 0
    /// Space that comes back for certain when the object is gone.
    public private(set) var guaranteedSize: Int64 = 0
    public private(set) var fileCount = 0
    public private(set) var latestChange: Date?
    /// Folders and files the app could not read. The totals are then too small.
    public private(set) var unreadable = 0
    public private(set) var cloudOnly = 0
    public private(set) var otherVolumes = 0
    /// A `.git` somewhere inside.
    public private(set) var hasRepository = false
    private var hardLinks: [UInt64: HardLink] = [:]

    private struct HardLink {
        var seen = 1
        var total: Int
        var size: Int64
        var privateSize: Int64
    }

    /// Measures a file, a symlink itself or a whole folder.
    public static func measure(_ path: String) async throws -> DiskUsage {
        let root = try FolderEntry(path: path)
        var usage = DiskUsage()
        usage.add(root)
        if root.kind == .folder, !root.isCloudOnly {
            let volume = try FileStatus(path: path).identity.volumeID
            var pending = [path]
            while !pending.isEmpty {
                // More workers mostly wait for each other (decision 0014). Each returns early to share what it found.
                let batches = stride(from: 0, to: min(2, pending.count), by: 1).map { first in
                    stride(from: first, to: pending.count, by: 2).map { pending[$0] }
                }
                pending = []
                try await withThrowingTaskGroup(of: (DiskUsage, [String]).self) { group in
                    for batch in batches { group.addTask { try walk(batch, volume: volume) } }
                    for try await (part, rest) in group {
                        usage.merge(part)
                        pending += rest
                    }
                }
            }
        }
        usage.finish()
        return usage
    }

    private static func walk(_ folders: [String], volume: dev_t) throws -> (DiskUsage, [String]) {
        var usage = DiskUsage()
        var stack = folders
        var visited = 0
        while visited < 512, let folder = stack.popLast() {
            visited += 1
            var seen = 0
            do {
                let isSameVolume = try FolderEntry.forEach(in: folder, volume: volume) { entry in
                    seen += 1
                    if seen % 256 == 1 { try Task.checkCancellation() }
                    if entry.name == ".git" { usage.hasRepository = true }
                    if usage.add(entry) { stack.append(folder + "/" + entry.name) }
                }
                if !isSameVolume { usage.otherVolumes += 1 }
            } catch is POSIXError {
                usage.unreadable += 1
            }
        }
        return (usage, stack)
    }

    /// - Returns: `true` for a folder whose content must be read too.
    @discardableResult
    mutating func add(_ entry: FolderEntry) -> Bool {
        if entry.isUnreadable {
            unreadable += 1
            return false
        }
        if entry.isCloudOnly {
            cloudOnly += 1
            return false
        }
        if entry.kind != .symlink, let date = entry.modifiedAt { latestChange = max(latestChange ?? date, date) }
        if entry.kind == .folder { return true }
        fileCount += 1
        guard entry.linkCount > 1 else {
            size += entry.size
            guaranteedSize += entry.privateSize
            return false
        }
        hardLinks[
            entry.fileID,
            default: HardLink(seen: 0, total: entry.linkCount, size: entry.size, privateSize: entry.privateSize)
        ]
        .seen += 1
        return false
    }

    private mutating func merge(_ other: DiskUsage) {
        size += other.size
        guaranteedSize += other.guaranteedSize
        fileCount += other.fileCount
        if let date = other.latestChange { latestChange = max(latestChange ?? date, date) }
        unreadable += other.unreadable
        cloudOnly += other.cloudOnly
        otherVolumes += other.otherVolumes
        hasRepository = hasRepository || other.hasRepository
        hardLinks.merge(other.hardLinks) { mine, theirs in
            var link = mine
            link.seen += theirs.seen
            return link
        }
    }

    /// A hard-linked file counts once, and its space is freed only when every link is inside.
    private mutating func finish() {
        for link in hardLinks.values {
            size += link.size
            if link.seen >= link.total { guaranteedSize += link.privateSize }
        }
        hardLinks = [:]
    }
}
