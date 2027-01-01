import DustpanModel
import DustpanSystem
import Foundation

/// Counts what the project folders and `~/Library` take. Only reads, and suggests nothing (SPC-001).
public struct SpaceScanner: Sendable {
    let settings: ScanSettings
    /// Without Full Disk Access macOS would ask the user about every container.
    let seesContainers: Bool
    /// Another one in tests: what it is asked for is all the map ever opens.
    var read: @Sendable (_ folder: String, _ volume: dev_t, _ body: (FolderEntry) throws -> Void) throws -> Bool = {
        try FolderEntry.forEach(in: $0, volume: $1, body: $2)
    }

    public init(_ settings: ScanSettings) { self.init(settings, seesContainers: FullDiskAccess.isGranted) }

    package init(_ settings: ScanSettings, seesContainers: Bool) {
        self.settings = settings
        self.seesContainers = seesContainers
    }

    /// One folder after another: the Mac stays quick, and a file with several names counts where it was seen first.
    /// - Parameter report: how far it is, from 0 to 1 and never back, and the folder it is in.
    @concurrent public func scan(report: @Sendable (Double, String) -> Void) async throws -> SpaceMap {
        var map = SpaceMap()
        // A file number is unique only on its own disk.
        var hardLinks: [dev_t: Set<UInt64>] = [:]
        var progress = 0.0
        var reported = ContinuousClock.now - .seconds(1)
        let roots = roots
        for root in roots {
            let id = map.add(root, to: nil)
            guard let volume = try? FileStatus(path: root).identity.volumeID else {
                map.setState(.unreadable, of: id)
                progress += 1 / Double(roots.count)
                continue
            }
            if (try? FolderEntry(path: root).isCloudOnly) != false {
                map.setState(.cloudOnly, of: id)
                progress += 1 / Double(roots.count)
                continue
            }
            var pending = [(id: id, path: root, share: 1 / Double(roots.count))]
            while let folder = pending.popLast() {
                try Task.checkCancellation()
                if .now - reported > .milliseconds(100) {
                    reported = .now
                    report(progress, folder.path)
                }
                if settings.places.isPrivate(folder.path) {
                    map.setState(.protected, of: folder.id)
                    progress += folder.share
                    continue
                }
                if !seesContainers, folder.path.hasSuffix(settings.home + "/Library/Containers") {
                    map.setState(.unreadable, of: folder.id)
                    progress += folder.share
                    continue
                }
                var size: Int64 = 0
                var inside: [(id: Int, path: String)] = []
                var seen = 0
                do {
                    let isSameVolume = try read(folder.path, volume) { entry in
                        seen += 1
                        if seen % 256 == 0 { try Task.checkCancellation() }
                        if entry.kind == .folder || entry.isUnreadable {
                            let id = map.add(entry.name, to: folder.id)
                            if entry.isUnreadable {
                                map.setState(.unreadable, of: id)
                            } else if entry.isCloudOnly {
                                map.setState(.cloudOnly, of: id)
                            } else {
                                inside.append((id, folder.path + "/" + entry.name))
                            }
                        } else if entry.linkCount < 2 || hardLinks[volume, default: []].insert(entry.fileID).inserted {
                            size += entry.size
                        }
                    }
                    if !isSameVolume { map.setState(.otherVolume, of: folder.id) }
                } catch let error as POSIXError {
                    // Gone since its parent was read: there is nothing to count.
                    if error.code != .ENOENT { map.setState(.unreadable, of: folder.id) }
                }
                map.setFilesSize(size, of: folder.id)
                // Nobody knows how much is left, so every folder shares its part equally between what is inside.
                if inside.isEmpty { progress += folder.share }
                for next in inside { pending.append((next.id, next.path, folder.share / Double(inside.count))) }
            }
        }
        map.finish()
        return map
    }

    /// A folder inside another one is counted there, unless it is on another disk: the map does not go there by itself.
    private var roots: [String] {
        var roots: [String] = []
        let all = (settings.projectFolders + [settings.home + "/Library"]).map { path in
            let path = ResolvedPath.follow(path) ?? path
            // The second path of the same folder would count it twice.
            let data = "/System/Volumes/Data"
            return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
        }
        func volume(_ path: String) -> dev_t? { try? FileStatus(path: path).identity.volumeID }
        for path in Set(all).sorted()
        where !roots.contains(where: { path.hasPrefix($0 + "/") && volume(path) == volume($0) }) { roots.append(path) }
        return roots
    }
}
