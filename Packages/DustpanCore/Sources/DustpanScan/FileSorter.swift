import DustpanModel
import DustpanSystem
import Foundation

/// Decides where the files of Downloads belong. Only reads.
public struct FileSorter: Sendable {
    let settings: ScanSettings
    let rules: [SortRule]
    /// The language of folders that do not exist yet (FR-321).
    let isUkrainian: Bool
    let now: Date

    public init(_ settings: ScanSettings, rules: [SortRule], isUkrainian: Bool, now: Date = .now) {
        self.settings = settings
        self.rules = rules
        self.isUkrainian = isUkrainian
        self.now = now
    }

    /// How many files of Downloads a rule would take on its own.
    public func count(for rule: SortRule) async -> Int {
        let sorter = FileSorter(settings, rules: [rule], isUkrainian: isUkrainian, now: now)
        return ((try? await sorter.plan()) ?? []).count { $0.item.reason != .sorted(rule: nil) }
    }

    private var downloads: String { settings.home + "/Downloads" }

    /// Files only from the top level. What fits nothing stays (FR-320, FR-322).
    public func plan() async throws -> [SortMove] {
        guard (try? FileStatus(path: downloads)) != nil else { return [] }
        let entries = try FolderEntry.list(downloads).map(\.entry)
        let folders = entries.filter { $0.kind == .folder && !$0.isCloudOnly }.map(\.name).sorted()
        let processes = RunningProcesses()
        var moves: [SortMove] = []
        for entry in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        where entry.kind == .file {
            try Task.checkCancellation()
            let path = downloads + "/" + entry.name
            guard !settings.places.contains(path), Self.isReady(path, processes, now: now),
                let (folder, rule) = target(of: entry.name, path, folders),
                let status = try? FileStatus(path: path)
            else { continue }
            let item = Item(
                kind: .file,
                path: path,
                size: entry.size,
                guaranteedSize: entry.privateSize,
                identity: status.identity,
                reason: .sorted(rule: rule)
            )
            let name = (FileName.available(folder + "/" + entry.name) as NSString).lastPathComponent
            moves.append(SortMove(item: item, folder: folder, name: name))
        }
        return moves
    }

    /// The first rule of the user that fits, then the type of the file (FR-324).
    private func target(of name: String, _ path: String, _ folders: [String]) -> (folder: String, rule: String?)? {
        let added =
            rules.isEmpty ? nil : FileDates.added(of: path) ?? (try? FileStatus(path: path))?.identity.modifiedAt
        if let rule = rules.first(where: {
            $0.matches(name: name, added: added, sources: { FileDates.sources(of: path) }, now: now)
        }) {
            // With an unusable folder the file waits: the user did not want it to go by its type.
            return Self.accepts(rule.folder, settings).map { ($0, rule.name) }
        }
        guard let category = FileCategory(fileName: name) else { return nil }
        // An excluded folder, or a file with its name: the file stays where it is.
        return folder(for: category, folders).flatMap { Self.accepts(downloads + "/" + $0, settings) }.map { ($0, nil) }
    }

    private func folder(for category: FileCategory, _ folders: [String]) -> String? {
        if let existing = folders.first(where: { FileCategory(folderName: $0) == category }) { return existing }
        switch category.fallback {
        case .create: return isUkrainian ? category.ukrainianName : category.englishName
        case .use(let other): return folder(for: other, folders)
        case .leaveFile: return nil
        }
    }

    /// Downloads itself may be a symlink.
    package static func downloads(of home: String) -> String {
        ResolvedPath.follow(home + "/Downloads") ?? home + "/Downloads"
    }

    /// Where files of a rule may go: only inside Downloads, not into a protected place and not to another disk (FR-325).
    /// - Returns: the real path, also when the folder does not exist yet; `nil` when it cannot be used.
    public static func accepts(_ folder: String, _ settings: ScanSettings) -> String? {
        accepts(folder, home: settings.home, places: settings.places)
    }

    package static func accepts(_ folder: String, home: String, places: ProtectedPlaces) -> String? {
        guard folder.hasPrefix("/") else { return nil }
        var existing = folder
        var missing: [String] = []
        while (try? FileStatus(path: existing)) == nil, existing.count > 1 {
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        guard let real = ResolvedPath.follow(existing), let status = try? FileStatus(path: real), status.isFolder,
            !status.isCloudOnly, !FolderEntry.isPackage(real),
            status.identity.volumeID == (try? FileStatus(path: home))?.identity.volumeID
        else { return nil }
        let path = ([real] + missing).joined(separator: "/")
        return path.hasPrefix(downloads(of: home) + "/") && !places.contains(path + "/file") ? path : nil
    }

    /// Keynote and private keys share an extension; a Keynote file is an archive.
    package static func isSecret(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return SecretFile.matches(name) && !(name.lowercased().hasSuffix(".key") && FileContent.isArchive(path))
    }

    /// Not hidden, not a key, not only in iCloud, and nobody is still writing it (FR-307, FR-328).
    package static func isReady(_ path: String, _ processes: RunningProcesses, now: Date = .now) -> Bool {
        let name = (path as NSString).lastPathComponent
        let unfinished: Set = ["crdownload", "download", "part", "partial"]
        guard !name.hasPrefix("."), !unfinished.contains((name as NSString).pathExtension.lowercased()),
            // Firefox keeps an empty file with the final name next to the unfinished one.
            (try? FileStatus(path: path + ".part")) == nil,
            let status = try? FileStatus(path: path), !status.isFolder, !status.isSymlink, !status.isCloudOnly,
            !isSecret(path), !processes.isWritten(path)
        else { return false }
        return abs(now.timeIntervalSince(status.identity.modifiedAt)) > 60
    }
}

public enum FileName {
    /// The path itself when it is free, otherwise `report 2.pdf`, `report 3.pdf`, the way Finder does it.
    public static func available(_ path: String) -> String {
        let fileExtension = (path as NSString).pathExtension
        let base = fileExtension.isEmpty ? path : (path as NSString).deletingPathExtension
        var candidate = path
        var number = 2
        while (try? FileStatus(path: candidate)) != nil {
            candidate = "\(base) \(number)" + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
            number += 1
        }
        return candidate
    }
}
