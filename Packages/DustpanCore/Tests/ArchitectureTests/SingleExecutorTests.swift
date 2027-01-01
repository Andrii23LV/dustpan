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
func `SAFE-024 only DustpanExecution writes files, so their rights are set in one place`() throws {
    // The demo makes its own sample files and is not a part of the release.
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources")
    where !file.path.contains("/DustpanExecution/") && file.lastPathComponent != "DemoData.swift" {
        for line in try lines(of: file)
        where ["write(to", "createDirectory", "createFile", "chmod", "O_CREAT"].contains(where: line.contains) {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
}

@Test
func `PRV-SAFE-011 previews cannot reach the executor and keep nothing`() throws {
    let package = try String(contentsOf: root.appending(path: "Packages/DustpanCore/Package.swift"), encoding: .utf8)
    #expect(package.contains(#".target(name: "DustpanPreview", dependencies: ["DustpanModel", "DustpanSystem"])"#))
    let forbidden = [
        "import DustpanExecution", "import DustpanScan", "O_WRONLY", "O_RDWR", "O_CREAT", "write(", "createFile",
        "createDirectory", "setAttributes", "setxattr", "removexattr", "UserDefaults", "Logger(", "os_log", "NSLog",
        "print(",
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

/// Without these the system would let other programs into the process, which may read what Dustpan may read.
@Test
func `SAFE-025 the app is built with the hardened runtime and asks for no exceptions`() throws {
    let project = try String(contentsOf: root.appending(path: "Dustpan.xcodeproj/project.pbxproj"), encoding: .utf8)
    #expect(project.components(separatedBy: "ENABLE_HARDENED_RUNTIME = YES;").count == 3, "Debug and Release")
    #expect(!project.contains("ENABLE_HARDENED_RUNTIME = NO") && !project.contains("XCRemoteSwiftPackageReference"))
    let config = try String(contentsOf: root.appending(path: "Config/Dustpan.xcconfig"), encoding: .utf8)
    for text in [project, config] {
        #expect(!text.contains("ENTITLEMENTS") && !text.contains("RUNTIME_EXCEPTION") && !text.contains("INJECT"))
    }
    #expect(!config.contains("HARDENED"))
}

@Test
func `SAFE-025 the workflow reads only and runs only pinned actions`() throws {
    let folder = root.appending(path: ".github/workflows")
    for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("\npermissions:\n  contents: read\n") && !text.contains("write"))
        #expect(!text.contains("secrets."))
        for line in try lines(of: file) where line.contains("uses:") {
            #expect(line.contains(/uses: [\w\/-]+@[0-9a-f]{40} # v[0-9.]+$/), "\(line)")
        }
    }
}

/// The app has no code for the network (PERF-008). The one exception is Docker on this Mac: Dustpan starts `docker`,
/// which talks to it through a local socket, and refuses any other address (FR-201).
/// `git` has no network either, see `Git.sandbox`.
@Test
func `PERF-008 nothing in the code can reach the network`() throws {
    let forbidden = [
        "URLSession", "NSURLConnection", "URLRequest", "import Network", "NWConnection", "NWListener", "NWBrowser",
        "CFNetwork", "CFHTTP", "CFSocket", "CFStream", "InputStream(url", "NetService", "import WebKit", "WKWebView",
        "WebView", "AsyncImage", "socket(", "connect(", "getaddrinfo", "gethostbyname", "import CloudKit",
        "import MultipeerConnectivity", "http://", "https://", "/curl",
    ]
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources") {
        for line in try lines(of: file) where forbidden.contains(where: line.contains) {
            // A sample address that the demo shows as text.
            if file.lastPathComponent.hasPrefix("Demo"), line.contains("example.com") { continue }
            Issue.record("\(file.lastPathComponent): \(line)")
        }
        // Reading from an address is a download. Addresses for the system start with its own scheme.
        for line in try lines(of: file) where line.contains("URL(string:") {
            #expect(line.contains("x-apple.systempreferences:"), "\(file.lastPathComponent)")
        }
    }
}

/// Names of folders are private: none of them goes to a log, and the map of the space stays in memory.
@Test
func `SPC-007 nothing is logged, and the map is not saved`() throws {
    let logging = ["print(", "Logger(", "os_log", "NSLog", "import OSLog", "import os\n"]
    let saving = ["Codable", "Encodable", "UserDefaults", "atabase", "JSONEncoder"]
    var maps = 0
    for file in try sources("Dustpan", "Packages/DustpanCore/Sources") {
        let isMap = file.lastPathComponent.hasPrefix("Space")
        if isMap { maps += 1 }
        for line in try lines(of: file) where (logging + (isMap ? saving : [])).contains(where: (line + "\n").contains)
        {
            Issue.record("\(file.lastPathComponent): \(line)")
        }
    }
    #expect(maps == 4)
}
