import DustpanSystem
import Foundation
import Testing

@testable import DustpanPreview

private func preview(_ path: String, limit: Int = 100) async throws -> PreviewContent {
    var folder = FolderPreview(path: path, identity: try FileStatus(path: path).identity)
    folder.limit = limit
    return await folder.preview(isRevealed: false)
}

@Test func `PRV-030 folder lists the largest first and counts the rest`() async throws {
    let folder = try Folder()
    for index in 1...11 {
        _ = try folder.file("\(index).txt", Data(repeating: 1, count: index * 20_000))
    }
    let inner = folder.path + "/inner/deep"
    try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
    for name in ["a", "b"] {
        try Data(repeating: 1, count: 500_000).write(to: URL(filePath: inner + "/" + name))
    }
    guard case .folder(let all) = try await preview(folder.path) else {
        Issue.record("No list")
        return
    }
    #expect(all.entries.map(\.name) == ["inner"] + (1...11).reversed().map { "\($0).txt" })
    #expect(all.entries[0].isFolder && all.entries[0].fileCount == 2 && all.entries[0].size >= 1_000_000)
    #expect(all.fileCount == 13 && all.more == 0)
    guard case .folder(let part) = try await preview(folder.path, limit: 10) else {
        Issue.record("No list")
        return
    }
    #expect(part.entries.count == 10 && part.more == 2 && part.fileCount == 13)
}

@Test func `PRV-SAFE-012 a symlink in a folder is not entered`() async throws {
    let folder = try Folder()
    let other = try Folder()
    _ = try other.file("big.bin", Data(repeating: 1, count: 900_000))
    try FileManager.default.createSymbolicLink(atPath: folder.path + "/link", withDestinationPath: other.path)
    guard case .folder(let contents) = try await preview(folder.path) else {
        Issue.record("No list")
        return
    }
    #expect(contents.entries.count == 1 && !contents.entries[0].isFolder && contents.entries[0].size < 10_000)
}

@Test func `PRV-SAFE-010 another folder at the same place is not listed`() async throws {
    let folder = try Folder()
    let path = folder.path + "/a"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    let old = FolderPreview(path: path, identity: try FileStatus(path: path).identity)
    // A new file changes the date of the folder, but it is still the same folder.
    _ = try folder.file("a/new.txt")
    guard case .folder = await old.preview(isRevealed: false) else {
        Issue.record("The same folder must be listed")
        return
    }
    try FileManager.default.moveItem(atPath: path, toPath: folder.path + "/b")
    #expect(await old.preview(isRevealed: false) == .unavailable(.missing))
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    #expect(await old.preview(isRevealed: false) == .unavailable(.changed))
}

@Test func `PRV-030 counting stops when another row is selected`() async throws {
    let folder = try Folder()
    _ = try folder.file("a.txt")
    let source = FolderPreview(path: folder.path, identity: try FileStatus(path: folder.path).identity)
    let task = Task {
        while !Task.isCancelled { await Task.yield() }
        return await source.preview(isRevealed: false)
    }
    task.cancel()
    guard case .unavailable = await task.value else {
        Issue.record("A cancelled count must not look like a result")
        return
    }
}

@Test func `PRV-030 a folder without access is not shown as empty`() async throws {
    let folder = try Folder()
    _ = try folder.file("a.txt")
    let locked = folder.path + "/locked"
    try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: false)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
    guard case .folder(let contents) = try await preview(folder.path) else {
        Issue.record("No list")
        return
    }
    #expect(contents.entries.first { $0.name == "locked" }?.note == .unreadable)
    #expect(contents.entries.first { $0.name == "a.txt" }?.note == nil)
    #expect(!contents.isComplete)
}

@Test func `SAFE-007 a disk mounted in the folder is not counted`() async throws {
    let folder = try Folder()
    let images = try Folder()
    let mount = folder.path + "/disk"
    try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: false)
    func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
    let image = images.path + "/test.dmg"
    try hdiutil("create", "-size", "8m", "-fs", "APFS", "-volname", "DustpanTest", image)
    try hdiutil("attach", image, "-mountpoint", mount, "-nobrowse")
    defer { try? hdiutil("detach", mount, "-force") }
    try Data(count: 2_000_000).write(to: URL(filePath: mount + "/big.bin"))
    guard case .folder(let contents) = try await preview(folder.path) else {
        Issue.record("No list")
        return
    }
    #expect(contents.entries.map(\.note) == [.otherVolume] && contents.entries[0].size == 0)
    #expect(contents.fileCount == 0)
}
