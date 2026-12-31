import Foundation
import Testing

/// Calls that change the disk. They may appear only in DustpanExecution.
private let destructive = [
    "trashItem", "moveItem", "copyItem", "removeItem", "replaceItem", "recycle(", "unlink", "rmdir", "rename(",
    "renamex_np", "renameat", "removefile", "truncate(", "Process()", "posix_spawn", "execv",
    // git and docker
    "\"remove\"", "\"rm\"", "\"prune\"", "\"add\"", "\"checkout\"", "\"reset\"", "\"clean\"", "--force",
]

/// <root>/Packages/DustpanCore/Tests/ArchitectureTests/<this file>
private let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

private func sources(_ folders: String...) throws -> [URL] {
    try folders.flatMap { folder in
        try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}

private func lines(of file: URL) throws -> [Substring] {
    try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
}

@Test
func `SAFE-001 only DustpanExecution changes the disk`() throws {
    let files = try sources("Dustpan", "Packages/DustpanCore/Sources")
        .filter { !$0.path.contains("/DustpanExecution/") }
    for file in files {
        for line in try lines(of: file)
        where destructive.contains(where: line.contains)
            // The one place that starts programs. What it may start is checked by the words above.
            && !(file.lastPathComponent == "Command.swift" && line.contains("= Process()"))
        {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
    #expect(files.count >= 5, "The sources were not found")
}

@Test
func `PRV-SAFE-011 previews cannot reach the executor and keep nothing`() throws {
    let package = try String(contentsOf: root.appending(path: "Packages/DustpanCore/Package.swift"), encoding: .utf8)
    #expect(package.contains(#".target(name: "DustpanPreview", dependencies: ["DustpanModel", "DustpanSystem"])"#))
    let forbidden = [
        "import DustpanExecution", "import DustpanScan", "O_WRONLY", "O_RDWR", "O_CREAT", "write(", "createFile",
        "createDirectory", "setAttributes", "setxattr", "removexattr", "UserDefaults", "Logger(", "os_log", "NSLog",
        "print(", "URLSession",
    ]
    let files = try sources("Packages/DustpanCore/Sources/DustpanPreview")
    for file in files {
        for line in try lines(of: file) where forbidden.contains(where: line.contains) {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
    #expect(!files.isEmpty, "The sources were not found")
}

@Test
func `PRV-SAFE-007 Quick Look is called only where the type was checked`() throws {
    let allowed: Set = ["Thumbnails.swift", "QuickLookView.swift"]
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources") where !allowed.contains(file.lastPathComponent) {
        for line in try lines(of: file)
        where ["import QuickLook", "import Quartz", "QLThumbnail", "QLPreview", "quickLookPreview", "qlmanage"]
            .contains(
                where: line.contains
            )
        {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
}

/// Names and contents of files must not get into the system log.
@Test
func `PRV-SAFE-006 nothing is logged`() throws {
    let words = ["Logger(", "os_log", "NSLog", "print(", "dump("]
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources") {
        for line in try lines(of: file) where words.contains(where: line.contains) {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
}

/// Everything else only shows that a file is in iCloud.
@Test
func `PRV-SAFE-003 only one button downloads`() throws {
    let files = try sources("Dustpan", "Packages/DustpanCore/Sources")
    for word in ["startDownloadingUbiquitousItem", "CloudFiles.download("] {
        let uses = try files.flatMap(lines).filter { $0.contains(word) }
        #expect(uses.count == 1, "\(word)")
    }
}

/// Any reading changes this date, a preview too, so it says nothing about the user.
@Test
func `PRV-SAFE-002 nothing depends on the access time`() throws {
    let words = ["st_atimespec", "contentAccessDate", "ATTR_CMN_ACCTIME", "kMDItemContentAccess"]
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources") {
        for line in try lines(of: file) where words.contains(where: line.contains) {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
}
