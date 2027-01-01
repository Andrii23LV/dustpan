import DustpanModel
import DustpanSystem
import Foundation

/// Old files, installers and duplicates in Downloads, Desktop and Documents. Only reads.
public struct FilesScanner: Sendable {
    let settings: ScanSettings
    let now: Date
    let dates: @Sendable (String) -> FileDates
    let appFolders: [String]
    let isInstalled: @Sendable (InstallerPackage) -> Bool
    /// Smaller old files in Desktop and Documents are not worth a look (FR-302).
    let minimumSize: Int64

    public init(_ settings: ScanSettings) {
        self.init(settings, dates: { FileDates(of: $0) })
    }

    /// For the demo: its files are new on this disk, only their dates of change are made up.
    public static func trustingChangeDates(_ settings: ScanSettings, minimumSize: Int64) -> FilesScanner {
        FilesScanner(
            settings,
            dates: { FileDates(changed: FileDates(of: $0).changed) },
            appFolders: [settings.home + "/Applications"],
            minimumSize: minimumSize
        )
    }

    package init(
        _ settings: ScanSettings,
        now: Date = .now,
        dates: @escaping @Sendable (String) -> FileDates,
        appFolders: [String]? = nil,
        isInstalled: @escaping @Sendable (InstallerPackage) -> Bool = \.isInstalled,
        minimumSize: Int64 = 100_000_000
    ) {
        self.settings = settings
        self.now = now
        self.dates = dates
        self.appFolders = appFolders ?? ["/Applications", settings.home + "/Applications"]
        self.isInstalled = isInstalled
        self.minimumSize = minimumSize
    }

    public func scan() -> AsyncStream<ScanEvent> {
        .scan { await run($0) }
    }

    private var downloads: String { settings.home + "/Downloads" }

    private var bigFileFolders: [String] {
        let cloud = settings.home + "/Library/Mobile Documents/com~apple~CloudDocs"
        // Only when the user has turned it on.
        let isOpen = !settings.places.contains(cloud + "/file")
        return [settings.home + "/Desktop", settings.home + "/Documents"] + (isOpen ? [cloud] : [])
    }

    private func run(_ send: @Sendable (ScanEvent) -> Void) async {
        let installers = Installers(self)
        for path in downloadsContent(send) {
            guard !Task.isCancelled else { return }
            send(.checking(path))
            do {
                if let finding = try await finding(for: path, installers) { send(.finding(finding)) }
            } catch {
                if !Task.isCancelled { send(.unreadable(path)) }
            }
        }
        for folder in bigFileFolders {
            for file in files(in: folder, send) where file.size > minimumSize {
                guard !Task.isCancelled else { return }
                send(.checking(file.path))
                if let finding = try? await finding(for: file.path, installers) { send(.finding(finding)) }
            }
        }
        for finding in duplicates(send) { send(.finding(finding)) }
    }

    // MARK: Old files

    /// The top level, and what sorting has put into its folders (FR-301).
    private func downloadsContent(_ send: (ScanEvent) -> Void) -> [String] {
        list(downloads, send).flatMap { entry in
            guard entry.isFolder, FileCategory(folderName: entry.name) != nil else { return [entry.path] }
            return list(entry.path, send).map(\.path)
        }
    }

    /// An app was added to or taken from the folders with apps. An update of an app counts too.
    /// shortcut: not the folders inside them, look there when people keep apps in folders.
    public func appsChanged(since date: Date) -> Bool {
        appFolders.contains { folder in
            (try? FileStatus(path: folder)).map { $0.identity.modifiedAt > date } ?? false
        }
    }

    private func finding(for path: String, _ installers: Installers) async throws -> Finding? {
        let entry = try FolderEntry(path: path)
        let isPackage = entry.kind == .folder && FolderEntry.isPackage(path)
        guard isAllowed(path, entry), entry.kind != .symlink else { return nil }
        var changed = entry.modifiedAt
        var size = (entry.size, entry.privateSize)
        if entry.kind == .folder {
            // The executor refuses these too: a project and a photo library are not forgotten downloads.
            let isKept = try FolderEntry.contains(in: path) {
                $0.name == ".git" || ProtectedPlaces.isMediaLibrary($0.name)
            }
            guard !isKept else { return nil }
            let usage = try await DiskUsage.measure(path)
            guard usage.unreadable == 0, usage.cloudOnly == 0 else { return nil }
            changed = usage.latestChange
            size = (usage.size, usage.guaranteedSize)
        }
        var dates = dates(path)
        dates.changed = [dates.changed, changed].compactMap(\.self).max()
        guard let reason = installers.reason(for: path) ?? reason(for: dates) else { return nil }
        let item = Item(
            kind: entry.kind == .folder && !isPackage ? .folder : .file,
            path: path,
            size: size.0,
            guaranteedSize: size.1,
            identity: try FileStatus(path: path).identity,
            reason: reason
        )
        return Finding(name: item.name, items: [item])
    }

    /// Every date that is known has to be old. A date in the future proves nothing (SAFE-015).
    private func reason(for dates: FileDates) -> Reason? {
        guard dates.added != nil || dates.changed != nil else { return nil }
        for date in [dates.added, dates.opened, dates.changed].compactMap(\.self) {
            guard let days = Age.days(since: date, now: now), days >= settings.thresholds.files else { return nil }
        }
        if let days = Age.days(since: dates.opened, now: now) { return .notOpened(days: days) }
        if let days = Age.days(since: dates.added, now: now) { return .added(days: days) }
        return Age.days(since: dates.changed, now: now).map { .unchanged(days: $0) }
    }

    /// An installer is of no use once its app is there, however new it is (FR-306).
    private struct Installers {
        let apps: InstalledApps
        let isInstalled: (InstallerPackage) -> Bool

        init(_ scanner: FilesScanner) {
            apps = InstalledApps(in: scanner.appFolders, places: scanner.settings.places)
            isInstalled = scanner.isInstalled
        }

        func reason(for path: String) -> Reason? {
            let name = (path as NSString).lastPathComponent
            switch (name as NSString).pathExtension.lowercased() {
            case "dmg": return apps.matching(diskImage: name).map { .installer(app: $0.name, isCertain: false) }
            case "pkg":
                guard let packages = try? InstallerPackage.contents(of: path), !packages.isEmpty,
                    packages.allSatisfy(isInstalled)
                else { return nil }
                return .installer(app: packages[0].identifier, isCertain: true)
            default: return nil
            }
        }
    }

    // MARK: Duplicates

    /// Size, then the first 64 KB, then everything (FR-303).
    private func duplicates(_ send: (ScanEvent) -> Void) -> [Finding] {
        let all = [downloads, settings.home + "/Desktop"].flatMap { files(in: $0, send) }
            .filter { !$0.isPackage && $0.size > 0 }
        var findings: [Finding] = []
        for candidates in Dictionary(grouping: all, by: \.length).values where candidates.count > 1 {
            for sameStart in Self.groups(candidates, limit: 64 * 1024) {
                guard !Task.isCancelled else { return [] }
                send(.checking(sameStart[0].path))
                for same in Self.groups(sameStart, limit: .max) {
                    if let finding = duplicate(same) { findings.append(finding) }
                }
            }
        }
        return findings
    }

    private static func groups(_ files: [File], limit: Int) -> [[File]] {
        Dictionary(grouping: files) { try? FileContent.digest(of: $0.path, limit: limit) }
            .filter { $0.key != nil && $0.value.count > 1 }.map(\.value)
    }

    private func duplicate(_ files: [File]) -> Finding? {
        // Two names of one file are not two copies.
        var known: Set<UInt64> = []
        var items = files.compactMap { file -> Item? in
            guard let identity = try? FileStatus(path: file.path).identity, known.insert(identity.fileID).inserted
            else { return nil }
            return Item(
                kind: .file,
                path: file.path,
                size: file.size,
                guaranteedSize: file.privateSize,
                identity: identity,
                reason: .duplicate(of: "")
            )
        }
        guard items.count > 1 else { return nil }
        // The one somebody has put into a folder is worth more than "report (1).pdf" in Downloads.
        items.sort {
            let depths = ($0.path.count { $0 == "/" }, $1.path.count { $0 == "/" })
            return depths.0 == depths.1
                ? ($0.name.count, $0.path) < ($1.name.count, $1.path) : depths.0 > depths.1
        }
        let kept = items.removeFirst()
        for index in items.indices { items[index].reason = .duplicate(of: kept.path) }
        return Finding(name: kept.name, items: items, duplicate: Finding.Duplicate(kept: kept))
    }

    // MARK: Folders

    private struct File {
        var path: String
        var name: String
        var isFolder: Bool
        var isPackage: Bool
        /// Space on the disk.
        var size: Int64
        var privateSize: Int64
        /// Bytes in the file.
        var length: Int64
    }

    private func isAllowed(_ path: String, _ entry: FolderEntry) -> Bool {
        !entry.name.hasPrefix(".") && !entry.isCloudOnly && !entry.isUnreadable && !settings.places.contains(path)
            && !SecretFile.matches(entry.name) && !settings.projectFolders.contains(path)
    }

    private func list(_ folder: String, _ send: (ScanEvent) -> Void) -> [File] {
        do {
            return try FolderEntry.list(folder).filter { isAllowed(folder + "/" + $0.entry.name, $0.entry) }
                .map { entry, isPackage in
                    File(
                        path: folder + "/" + entry.name,
                        name: entry.name,
                        isFolder: entry.kind == .folder && !isPackage,
                        isPackage: isPackage,
                        size: entry.size,
                        privateSize: entry.privateSize,
                        length: 0
                    )
                }
                .sorted { $0.name < $1.name }
        } catch {
            if (try? FileStatus(path: folder)) != nil { send(.unreadable(folder)) }
            return []
        }
    }

    private static let projectFiles: Set = [
        ".git", "package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml", "requirements.txt",
        "pom.xml", "build.gradle", "Gemfile", "composer.json", "Makefile", "CMakeLists.txt",
    ]

    /// Files anywhere inside, without projects and without looking into packages (FR-302).
    private func files(in root: String, _ send: (ScanEvent) -> Void) -> [File] {
        var result: [File] = []
        var pending = [root]
        while let folder = pending.popLast(), !Task.isCancelled {
            if folder != root, Self.projectFiles.contains(where: { (try? FileStatus(path: folder + "/" + $0)) != nil })
            {
                continue
            }
            for var file in list(folder, send) {
                if file.isFolder {
                    pending.append(file.path)
                } else if !file.isPackage, let status = try? FileStatus(path: file.path), !status.isSymlink {
                    file.length = status.identity.size
                    result.append(file)
                }
            }
        }
        return result
    }

    // MARK: Right before the action

    /// The same rules again (SAFE-004). Anything unclear means no.
    public func isStillValid(_ item: Item) async -> Bool {
        do {
            if case .duplicate(let kept) = item.reason {
                // The other copy has to be there, be another file and have the same content (FR-304).
                let (own, other) = (try FileStatus(path: item.path), try FileStatus(path: kept))
                guard !other.isSymlink, !other.isCloudOnly, own.identity.fileID != other.identity.fileID,
                    own.identity.size == other.identity.size
                else { return false }
                return try FileContent.digest(of: item.path) == FileContent.digest(of: kept)
            }
            let reason = try await finding(for: item.path, Installers(self))?.reason
            // Another date of the same file may be the one that counts now, but an installer needs its app.
            if case .installer = item.reason { return reason == item.reason }
            return reason != nil
        } catch {
            return false
        }
    }
}
