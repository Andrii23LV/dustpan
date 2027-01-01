import Darwin
import DustpanModel
import Foundation
import Synchronization
import Testing

@testable import DustpanScan
@testable import DustpanSystem

extension Fixture {
    fileprivate func space(exclusions: [String] = [], cloud: Bool = false, containers: Bool = true) -> SpaceScanner {
        let places = ProtectedPlaces.current(home: home, exclusions: exclusions, includesCloudDrive: cloud)
        let settings = ScanSettings(
            home: home,
            projectFolders: [home + "/Work"],
            thresholds: Thresholds(),
            places: places
        )
        return SpaceScanner(settings, seesContainers: containers)
    }

    fileprivate func fill(_ path: String, kilobytes: Int) throws {
        try write(path, String(repeating: "x", count: kilobytes * 1024))
    }
}

extension SpaceMap {
    fileprivate func folder(_ path: String) -> Folder? { folders.first { self.path(of: $0.id) == path } }
    /// -1 when it is not in the map.
    fileprivate func size(_ path: String) -> Int64 { folder(path)?.size ?? -1 }
}

@Test func `SPC-001 SPC-002 folders with the space they take, the largest first`() async throws {
    let fixture = try Fixture()
    try fixture.fill("Work/small/a", kilobytes: 4)
    try fixture.fill("Work/big/a", kilobytes: 64)
    try fixture.fill("Work/big/inside/b", kilobytes: 32)
    try fixture.fill("Work/readme", kilobytes: 8)
    try fixture.fill("Library/Caches/c", kilobytes: 16)
    let map = try await fixture.space().scan { _, _ in }
    #expect(map.roots.map { map.folders[$0].name } == [fixture.home + "/Work", fixture.home + "/Library"])
    let work = try #require(map.folder(fixture.home + "/Work"))
    #expect(work.size == 108 * 1024 && work.filesSize == 8 * 1024 && !work.isIncomplete)
    #expect(work.children.map { map.folders[$0].name } == ["big", "small"])
    #expect(map.size(fixture.home + "/Work/big") == 96 * 1024)
    #expect(map.size(fixture.home + "/Work/big/inside") == 32 * 1024)
}

@Test func `SPC-002 space on the disk and not the length, and a file with two names only once`() async throws {
    let fixture = try Fixture()
    try fixture.fill("Work/a/file", kilobytes: 40)
    try fixture.write("Library/Caches/one")
    #expect(link(fixture.home + "/Work/a/file", fixture.home + "/Work/a/again") == 0)
    #expect(link(fixture.home + "/Work/a/file", fixture.home + "/Library/Caches/again") == 0)
    // 1 GB long, and nothing on the disk.
    #expect(truncate(fixture.home + "/Work/a/file", 40 * 1024) == 0)
    let sparse = open(fixture.home + "/Work/sparse", O_CREAT | O_WRONLY, 0o600)
    #expect(ftruncate(sparse, 1 << 30) == 0)
    close(sparse)
    let map = try await fixture.space().scan { _, _ in }
    #expect(map.roots.reduce(0) { $0 + map.folders[$1].size } == 44 * 1024)
}

@Test func `SPC-003 links are not followed, and a folder inside another one counts once`() async throws {
    let fixture = try Fixture()
    try fixture.fill("Elsewhere/file", kilobytes: 64)
    try fixture.fill("Work/app/file", kilobytes: 4)
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Work/link",
        withDestinationPath: fixture.home + "/Elsewhere"
    )
    var scanner = fixture.space()
    var settings = scanner.settings
    settings.projectFolders += [fixture.home + "/Work/app", fixture.home + "/Work"]
    scanner = SpaceScanner(settings, seesContainers: true)
    let map = try await scanner.scan { _, _ in }
    #expect(map.roots.count == 2)
    let work = try #require(map.folder(fixture.home + "/Work"))
    #expect(work.size == 4 * 1024 && work.children.count == 1)
}

@Test func `SPC-003 a chosen folder on another disk counts, and the second path of a folder does not`() async throws {
    let fixture = try Fixture()
    try fixture.fill("Work/file", kilobytes: 4)
    try fixture.fill("Library/file", kilobytes: 4)
    var settings = fixture.space().settings
    // Every Mac has another volume here. Only the two folders themselves are looked at.
    settings.projectFolders += [
        "/System/Volumes", "/System/Volumes/VM", "/System/Volumes/Data" + fixture.home + "/Work",
    ]
    var scanner = SpaceScanner(settings, seesContainers: true)
    let read = scanner.read
    scanner.read = { $0.hasPrefix("/System") ? true : try read($0, $1, $2) }
    let map = try await scanner.scan { _, _ in }
    let roots = map.roots.map { map.folders[$0].name }
    #expect(
        roots.sorted()
            == [
                "/System/Volumes", "/System/Volumes/VM", fixture.home + "/Library", fixture.home + "/Work",
            ].sorted()
    )
}

@Test func `SPC-003 a folder that is only in iCloud is shown and never opened`() async throws {
    let fixture = try Fixture()
    try fixture.write("Work/app/file")
    var scanner = fixture.space()
    let opened = Mutex<[String]>([])
    let home = fixture.home
    // Only root can set `SF_DATALESS`, so the answer of the system is made by hand.
    scanner.read = { folder, volume, body in
        opened.withLock { $0.append(folder) }
        guard folder == home + "/Work" else { return true }
        for (name, isCloudOnly) in [("here", false), ("cloud", true)] {
            var entry = FolderEntry()
            entry.name = name
            entry.kind = .folder
            entry.isCloudOnly = isCloudOnly
            try body(entry)
        }
        return true
    }
    let map = try await scanner.scan { _, _ in }
    #expect(map.folder(home + "/Work/cloud")?.state == .cloudOnly)
    #expect(opened.withLock(\.self).contains(home + "/Work/here"))
    #expect(!opened.withLock(\.self).contains(home + "/Work/cloud"))
}

@Test func `SPC-004 private and excluded places are never opened`() async throws {
    let fixture = try Fixture()
    let hidden = [
        "Library/Mail", "Library/Messages", "Library/Keychains", "Library/Group Containers", "Library/Safari",
        "Library/Mobile Documents", "Library/Application Support/AddressBook", "Library/Containers/com.apple.Notes",
        "Work/Photos.photoslibrary", "Work/secret",
    ]
    for path in hidden { try fixture.fill(path + "/inside/file", kilobytes: 64) }
    try fixture.fill("Library/Containers/com.example.app/file", kilobytes: 4)
    var scanner = fixture.space(exclusions: [fixture.home + "/Work/secret"])
    let opened = Mutex<[String]>([])
    let read = scanner.read
    scanner.read = { folder, volume, body in
        opened.withLock { $0.append(folder) }
        return try read(folder, volume, body)
    }
    let map = try await scanner.scan { _, _ in }
    for path in hidden {
        let path = fixture.home + "/" + path
        let folder = try #require(map.folder(path))
        #expect(folder.state == .protected && folder.size == 0 && folder.isIncomplete && folder.children.isEmpty)
        #expect(!opened.withLock { $0.contains { $0.hasPrefix(path) } })
    }
    #expect(map.folder(fixture.home + "/Library")?.isIncomplete == true)
    #expect(map.size(fixture.home + "/Library/Containers/com.example.app") == 4 * 1024)
    // The user turned iCloud Drive on.
    let cloud = try await fixture.space(cloud: true).scan { _, _ in }
    #expect(cloud.size(fixture.home + "/Library/Mobile Documents") == 64 * 1024)
}

@Test func `SPC-005 what cannot be read is not an empty folder`() async throws {
    let fixture = try Fixture()
    try fixture.fill("Work/locked/file", kilobytes: 8)
    try fixture.write("Library/Containers/com.example.app/file")
    chmod(fixture.home + "/Work/locked", 0)
    defer { chmod(fixture.home + "/Work/locked", 0o700) }
    var settings = fixture.space().settings
    settings.projectFolders.append(fixture.home + "/Missing")
    let map = try await SpaceScanner(settings, seesContainers: false).scan { _, _ in }
    for path in ["Work/locked", "Library/Containers", "Missing"] {
        #expect(map.folder(fixture.home + "/" + path)?.state == .unreadable, "\(path)")
    }
    #expect(map.folder(fixture.home + "/Work")?.isIncomplete == true)
    #expect(map.folder(fixture.home + "/Library/Containers/com.example.app") == nil, "macOS would ask about it")
}

@Test func `SPC-005 a folder that changes meanwhile does not stop the map`() async throws {
    let fixture = try Fixture()
    for name in ["a", "b", "c"] { try fixture.fill("Work/\(name)/file", kilobytes: 4) }
    var scanner = fixture.space()
    let read = scanner.read
    let home = fixture.home
    scanner.read = { folder, volume, body in
        let result = try read(folder, volume, body)
        if folder == home + "/Work" {
            try FileManager.default.removeItem(atPath: home + "/Work/a")
            // Something else is at its place now.
            try FileManager.default.removeItem(atPath: home + "/Work/b")
            try FileManager.default.createSymbolicLink(atPath: home + "/Work/b", withDestinationPath: "/")
        }
        return result
    }
    let map = try await scanner.scan { _, _ in }
    #expect(map.size(home + "/Work") == 4 * 1024)
    #expect(map.folder(home + "/Work/a")?.state == .counted)
    #expect(map.folder(home + "/Work/b")?.state == .unreadable)
}

@Test func `SPC-005 folders deeper than a path can be are marked`() async throws {
    let fixture = try Fixture()
    try fixture.write("Work/file")
    // Paths have at most 1024 bytes, so the folders are made one from another.
    var parent = open(fixture.home + "/Work", O_RDONLY)
    for _ in 0..<700 {
        #expect(mkdirat(parent, "d", 0o700) == 0)
        let next = openat(parent, "d", O_RDONLY)
        close(parent)
        parent = next
    }
    close(parent)
    let map = try await fixture.space().scan { _, _ in }
    #expect(map.folder(fixture.home + "/Work")?.isIncomplete == true)
    #expect(map.folders.count > 300)
}

@Test func `SPC-006 the progress only grows, and after a stop no other folder is read`() async throws {
    let fixture = try Fixture()
    for number in 0..<40 { try fixture.write("Work/p\(number)/src/file") }
    var scanner = fixture.space()
    let read = scanner.read
    scanner.read = { folder, volume, body in
        Thread.sleep(forTimeInterval: 0.01)
        return try read(folder, volume, body)
    }
    let steps = Mutex<[Double]>([])
    _ = try await scanner.scan { step, _ in steps.withLock { $0.append(step) } }
    let seen = steps.withLock(\.self)
    #expect(seen.count > 3 && seen == seen.sorted() && seen.allSatisfy { (0...1.000_001).contains($0) })

    // Stopped while the third folder is read. The time would depend on the computer, the folders do not.
    let folders = Mutex(0)
    scanner.read = { folder, volume, body in
        if folders.withLock({
            $0 += 1
            return $0
        }) == 3 {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return try read(folder, volume, body)
    }
    let stopped = scanner
    let task = Task { try await stopped.scan { _, _ in } }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(folders.withLock(\.self) == 3)
}
