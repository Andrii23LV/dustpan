import Darwin
import DustpanModel
import Foundation
import Testing

@testable import DustpanSystem

/// A temporary folder that disappears with the test.
private final class Folder {
    let path: String

    init() throws {
        let url = URL.temporaryDirectory.appending(path: "dustpan-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = try #require(ResolvedPath.resolve(url.path))
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func file(_ name: String, megabytes: Int = 1) throws -> String {
        let file = path + "/" + name
        let parent = (file as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try Data((0..<megabytes * 1_048_576).map { _ in UInt8.random(in: 0...255) }).write(to: URL(filePath: file))
        return file
    }
}

private let megabyte: Int64 = 1_048_576

@Test func `FR-002 a folder is measured by the blocks it takes`() async throws {
    let folder = try Folder()
    _ = try folder.file("a.bin")
    _ = try folder.file("deep/er/b.bin", megabytes: 2)
    let usage = try await DiskUsage.measure(folder.path)
    #expect(usage.size == 3 * megabyte)
    #expect(usage.guaranteedSize == 3 * megabyte)
    #expect(usage.fileCount == 2)
    #expect(try await DiskUsage.measure(folder.path + "/a.bin").size == megabyte)
}

@Test func `FR-002 space shared with a clone is not promised`() async throws {
    let folder = try Folder()
    let original = try folder.file("inside/a.bin", megabytes: 2)
    #expect(clonefile(original, folder.path + "/clone.bin", 0) == 0)
    let usage = try await DiskUsage.measure(folder.path + "/inside")
    #expect(usage.size == 2 * megabyte)
    #expect(usage.guaranteedSize < megabyte / 2)
}

@Test func `FR-002 hard links count once and free space only together`() async throws {
    let folder = try Folder()
    let original = try folder.file("inside/a.bin")
    #expect(link(original, folder.path + "/inside/b.bin") == 0)
    var usage = try await DiskUsage.measure(folder.path + "/inside")
    #expect(usage.size == megabyte)
    #expect(usage.guaranteedSize == megabyte)

    #expect(link(original, folder.path + "/outside.bin") == 0)
    usage = try await DiskUsage.measure(folder.path + "/inside")
    #expect(usage.size == megabyte)
    #expect(usage.guaranteedSize == 0)
}

@Test func `FR-002 many folders give the same total as the file system`() async throws {
    let folder = try Folder()
    for index in 0..<1500 {
        let parent = "\(folder.path)/\(index % 30)/\(index)"
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try Data(count: 5000).write(to: URL(filePath: parent + "/файл.txt"))
    }
    let usage = try await DiskUsage.measure(folder.path)
    #expect(usage.fileCount == 1500)
    #expect(usage.size == 1500 * 8192)
}

@Test func `SAFE-006 symlinks are not followed`() async throws {
    let folder = try Folder()
    _ = try folder.file("target/big.bin", megabytes: 3)
    _ = try folder.file("inside/a.bin")
    #expect(symlink(folder.path + "/target", folder.path + "/inside/link") == 0)
    let usage = try await DiskUsage.measure(folder.path + "/inside")
    #expect(usage.size < 2 * megabyte)
    #expect(try FileStatus(path: folder.path + "/inside/link").isSymlink)
}

@Test func `SAFE-007 another volume inside the folder is skipped`() async throws {
    let folder = try Folder()
    _ = try folder.file("inside/a.bin")
    let mount = folder.path + "/inside/disk"
    try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
    func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
    let image = folder.path + "/test.dmg"
    try hdiutil("create", "-size", "8m", "-fs", "APFS", "-volname", "DustpanTest", image)
    try hdiutil("attach", image, "-mountpoint", mount, "-nobrowse")
    defer { try? hdiutil("detach", mount, "-force") }
    try Data(count: 2_000_000).write(to: URL(filePath: mount + "/big.bin"))

    let usage = try await DiskUsage.measure(folder.path + "/inside")
    #expect(usage.otherVolumes == 1)
    #expect(usage.size == megabyte)
}

@Test func `SAFE-008 a package is one item`() throws {
    let folder = try Folder()
    _ = try folder.file("Tool.app/Contents/MacOS/tool")
    _ = try folder.file("plain/a.bin")
    let items = try FolderEntry.list(folder.path)
    #expect(items.count == 2)
    #expect(items.first { $0.entry.name == "Tool.app" }?.isPackage == true)
    #expect(items.first { $0.entry.name == "plain" }?.isPackage == false)
}

/// Only root can set `SF_DATALESS`, so the entries are made by hand.
@Test func `SAFE-009 iCloud-only files are neither counted nor opened`() {
    var usage = DiskUsage()
    var entry = FolderEntry()
    entry.kind = .file
    entry.size = 100
    entry.isCloudOnly = true
    usage.add(entry)
    entry.kind = .folder
    let mustBeRead = usage.add(entry)
    #expect(!mustBeRead)
    #expect(usage.size == 0)
    #expect(usage.fileCount == 0)
    #expect(usage.cloudOnly == 2)
}

@Test func `ERR-004 an unreadable folder is reported, not hidden`() async throws {
    let folder = try Folder()
    _ = try folder.file("a.bin")
    _ = try folder.file("locked/b.bin")
    chmod(folder.path + "/locked", 0)
    defer { chmod(folder.path + "/locked", 0o700) }
    let usage = try await DiskUsage.measure(folder.path)
    #expect(usage.unreadable == 1)
    #expect(usage.size == megabyte)
}

@Test func `PERF-006 measuring can be cancelled`() async throws {
    let folder = try Folder()
    _ = try folder.file("a.bin")
    let path = folder.path
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await DiskUsage.measure(path)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func `SAFE-003 an object is found by its ID after a move`() throws {
    let folder = try Folder()
    let file = try folder.file("a.bin")
    let id = try FileStatus(path: file).identity.fileID
    let locator = try FileLocator(volumeOf: folder.path)
    #expect(locator.path(of: id) == file)
    try FileManager.default.moveItem(atPath: file, toPath: folder.path + "/b.bin")
    #expect(locator.path(of: id) == folder.path + "/b.bin")
    try FileManager.default.removeItem(atPath: folder.path + "/b.bin")
    #expect(locator.path(of: id) == nil)
}

@Test func `SAFE-005 symlinks and dots in parent folders are resolved`() throws {
    let folder = try Folder()
    _ = try folder.file("real/a.bin")
    #expect(symlink(folder.path + "/real", folder.path + "/link") == 0)
    #expect(ResolvedPath.resolve(folder.path + "/link/a.bin") == folder.path + "/real/a.bin")
    #expect(ResolvedPath.resolve(folder.path + "/real/../real/a.bin") == folder.path + "/real/a.bin")
    #expect(ResolvedPath.resolve(folder.path + "/link") == folder.path + "/link")
    #expect(ResolvedPath.resolve(folder.path + "/real/..") == nil)
    #expect(ResolvedPath.resolve("a.bin") == nil)
}
