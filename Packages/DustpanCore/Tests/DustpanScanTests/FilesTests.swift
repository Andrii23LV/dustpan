import DustpanModel
import Foundation
import Synchronization
import Testing

@testable import DustpanScan
@testable import DustpanSystem

private func day(_ days: Int) -> Date { Date.now - Double(days) * 86_400 }

extension Fixture {
    fileprivate func settings(exclusions: [String] = [], projects: [String] = []) -> ScanSettings {
        ScanSettings(
            home: home,
            projectFolders: projects.map { home + "/" + $0 },
            thresholds: Thresholds(),
            places: .current(home: home, exclusions: exclusions)
        )
    }

    fileprivate func files(
        _ dates: [String: FileDates] = [:],
        packages: Set<String> = [],
        minimumSize: Int64 = 0
    ) -> FilesScanner {
        FilesScanner(
            settings(),
            dates: { [home] in
                dates[String($0.dropFirst(home.count + 1))] ?? FileDates(changed: FileDates(of: $0).changed)
            },
            appFolders: [home + "/Applications"],
            isInstalled: { packages.contains($0.identifier) },
            minimumSize: minimumSize
        )
    }

    fileprivate func relative(_ path: String) -> String { String(path.dropFirst(home.count + 1)) }
}

extension FilesScanner {
    fileprivate func all() async -> [Finding] {
        var findings: [Finding] = []
        for await case .finding(let finding) in scan() { findings.append(finding) }
        return findings.sorted { $0.id < $1.id }
    }
}

// MARK: Old files

@Test(
    arguments: [
        (FileDates(added: day(120), opened: day(100), changed: day(200)), .notOpened(days: 100)),
        (FileDates(added: day(120), changed: day(200)), .added(days: 120)),
        (FileDates(changed: day(200)), .unchanged(days: 200)),
        // One fresh date is enough to keep it.
        (FileDates(added: day(120), opened: day(3), changed: day(200)), nil),
        (FileDates(added: day(3), opened: day(100), changed: day(200)), nil),
        // The date of opening alone is not enough, and a future date proves nothing.
        (FileDates(added: day(120), opened: day(-5), changed: day(200)), nil),
    ] as [(FileDates, Reason?)]
)
func `FR-300 a file is old when every known date is old`(dates: FileDates, reason: Reason?) async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.bin", date: day(200))
    let findings = await fixture.files(["Downloads/a.bin": dates]).all()
    #expect(findings.map(\.reason) == [reason].compactMap(\.self))
    #expect(findings.allSatisfy { !$0.isPreselected }, "FR-308")
}

@Test func `FR-301 a folder in Downloads is one item, a sorting folder is looked into`() async throws {
    let fixture = try Fixture()
    for path in ["Downloads/pack/a.txt", "Downloads/pack/deep/b.txt", "Downloads/images/c.png", "Downloads/fresh/a"] {
        try fixture.write(path, "text " + path)
    }
    try fixture.write("Downloads/fresh/deep/new.txt", date: .now)
    try fixture.write("Downloads/repo/.git/HEAD")
    try fixture.write("Downloads/photos/Old.photoslibrary/a")
    try fixture.age("Downloads/pack")
    let findings = await fixture.files().all()
    #expect(findings.map { fixture.relative($0.id) } == ["Downloads/images/c.png", "Downloads/pack"])
    #expect(findings.map(\.kind) == [.file, .folder])
}

@Test func `FR-302 only big files of Desktop and Documents, and nothing from projects`() async throws {
    let fixture = try Fixture()
    let big = String(repeating: "x", count: 100_000)
    try fixture.write("Desktop/big.mov", big)
    try fixture.write("Desktop/small.mov", "x")
    try fixture.write("Documents/deep/er/big.zip", big + "1")
    try fixture.write("Documents/repo/.git/HEAD")
    try fixture.write("Documents/repo/big.bin", big + "2")
    try fixture.write("Documents/app/package.json", "{}")
    try fixture.write("Documents/app/assets/big.bin", big + "3")
    let findings = await fixture.files(minimumSize: 50_000).all()
    #expect(findings.map { fixture.relative($0.id) } == ["Desktop/big.mov", "Documents/deep/er/big.zip"])
}

@Test func `FR-307 SAFE-018 hidden files, keys and links are never suggested`() async throws {
    let fixture = try Fixture()
    for name in [".hidden", ".env", "server.pem", "id.key", "a.p12", "b.jks"] {
        try fixture.write("Downloads/" + name)
        try fixture.write("Desktop/" + name)
    }
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Downloads/link",
        withDestinationPath: "/usr/bin/true"
    )
    #expect(await fixture.files().all().isEmpty)
}

@Test func `FR-306 a disk image is suggested when an app with its name is installed`() async throws {
    let fixture = try Fixture()
    try fixture.write("Applications/Figma.app/Contents/Info.plist", "")
    try fixture.write("Applications/Visual Studio Code.app/Contents/Info.plist", "")
    for name in ["Figma.dmg", "figma-125.4.2-arm64.dmg", "Visual-Studio-Code-universal.dmg"] {
        try fixture.write("Downloads/" + name, name, date: .now)
    }
    for name in ["Figma Plugins.dmg", "FigJam.dmg", "Code.dmg"] {
        try fixture.write("Downloads/" + name, name, date: .now)
    }
    let findings = await fixture.files().all()
    #expect(
        Dictionary(uniqueKeysWithValues: findings.map { ($0.name, $0.reason) }) == [
            "Figma.dmg": .installer(app: "Figma", isCertain: false),
            "figma-125.4.2-arm64.dmg": .installer(app: "Figma", isCertain: false),
            "Visual-Studio-Code-universal.dmg": .installer(app: "Visual Studio Code", isCertain: false),
        ]
    )
}

@Test func `FR-306 an installer package is recognized by its identifiers`() async throws {
    let fixture = try Fixture()
    try fixture.write("root/file")
    try FileManager.default.createDirectory(atPath: fixture.home + "/Downloads", withIntermediateDirectories: true)
    let (component, product) = (fixture.home + "/Downloads/tool.pkg", fixture.home + "/Downloads/suite.pkg")
    _ = try Command("/usr/bin/pkgbuild").run(
        [
            "--quiet", "--root", fixture.home + "/root", "--identifier", "com.example.tool", "--version", "1",
            "--install-location", "/tmp/never", component,
        ]
    )
    _ = try Command("/usr/bin/productbuild").run(["--quiet", "--package", component, product])
    let own = InstallerPackage(identifier: "com.example.tool", version: "1")
    #expect(try InstallerPackage.contents(of: component) == [own])
    #expect(try InstallerPackage.contents(of: product) == [own])
    let fresh = FileDates(added: .now)
    let dates = ["Downloads/tool.pkg": fresh, "Downloads/suite.pkg": fresh]
    #expect(await fixture.files(dates).all().isEmpty)
    let findings = await fixture.files(dates, packages: ["com.example.tool"]).all()
    #expect(findings.map(\.name) == ["suite.pkg", "tool.pkg"])
    #expect(findings[0].reason == .installer(app: "com.example.tool", isCertain: true))
}

@Test(arguments: ["", "xar!", "xar!" + String(repeating: "\u{7F}", count: 100), "not a package at all, just text"])
func `FR-306 a broken package is not an installer`(text: String) throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.pkg", text)
    let found = try? InstallerPackage.contents(of: fixture.home + "/Downloads/a.pkg")
    #expect(found ?? [] == [])
}

@Test func `FR-306 a record of the installer is not enough: the app must be there and not older`() throws {
    let fixture = try Fixture()
    try fixture.write("Applications/Tool.app/Contents/run")
    try fixture.write("usr/local/bin/tool")
    func isInstalled(_ version: String, _ files: [String], location: String = "") -> Bool {
        InstallerPackage(identifier: "com.example.tool", version: version)
            .isInstalled(["pkg-version": "2.9", "volume": fixture.home, "install-location": location], files: files)
    }
    #expect(isInstalled("2.9", ["Tool.app", "Tool.app/Contents"], location: "Applications"))
    #expect(isInstalled("2.5", ["Applications", "Applications/Tool.app"]))
    #expect(!isInstalled("2.10", ["Applications/Tool.app"]), "An update that is not installed yet")
    #expect(!isInstalled("2.9", ["Applications", "Applications/Gone.app"]))
    #expect(isInstalled("2.9", ["usr", "usr/local/bin/tool"]))
    #expect(!isInstalled("2.9", ["usr", "usr/local", "usr/local/bin/gone"]), "Folders of the system prove nothing")
}

/// A `.pkg` with this table of contents, followed by `files`.
private func package(_ table: Data, _ files: Data = Data()) throws -> Data {
    func number(_ value: Int, bytes: Int) -> Data {
        Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }
    let packed = Data([0x78, 0x9C]) + (try (table as NSData).compressed(using: .zlib) as Data)
    let header = Data("xar!".utf8) + number(28, bytes: 2) + number(1, bytes: 2)
    return header + number(packed.count, bytes: 8) + number(table.count, bytes: 8) + number(0, bytes: 4) + packed
        + files
}

private func entry(_ offset: Int, _ length: Int) -> String {
    "<file><data><offset>\(offset)</offset><length>\(length)</length></data><name>PackageInfo</name></file>"
}

@Test func `FR-306 a package that unpacks into gigabytes is given up`() throws {
    let fixture = try Fixture()
    try fixture.write("a.pkg")
    // 64 MB of zeros take 64 KB.
    try package(Data(count: 64 << 20)).write(to: URL(filePath: fixture.home + "/a.pkg"))
    #expect(try InstallerPackage.contents(of: fixture.home + "/a.pkg") == [])
}

private let info = "<pkg-info identifier=\"com.example.tool\" version=\"1\"/>"
private let entities =
    "<!DOCTYPE x [<!ENTITY a \"aaaaaaaaaa\">"
    + (0..<9).map {
        "<!ENTITY \("a" + String(repeating: "b", count: $0 + 1)) \""
            + String(repeating: "&a\(String(repeating: "b", count: $0));", count: 10) + "\">"
    }.joined() + "]>"

@Test(arguments: [
    // Deep enough to end a program that goes through a tree.
    ("a deep table", String(repeating: "<a>", count: 200_000) + String(repeating: "</a>", count: 200_000), info),
    ("a deep description", "<xar>\(entry(0, 1 << 19))</xar>", String(repeating: "<a>", count: 170_000)),
    ("entities", "\(entities)<xar><file><name>&abbbbbbbbb;</name></file></xar>", info),
    ("one part that cannot be read", "<xar>\(entry(0, info.utf8.count))\(entry(5, 20))</xar>", info),
    ("one part with a wrong place", "<xar>\(entry(0, info.utf8.count))\(entry(1 << 39, 20))</xar>", info),
    ("a negative length", "<xar>\(entry(0, -5))</xar>", info),
    ("a place behind the end", "<xar>\(entry(1 << 39, 50))</xar>", info),
    ("too many packages", "<xar>\(String(repeating: entry(0, info.utf8.count), count: 50_000))</xar>", info),
    ("a cut table", "<xar>\(entry(0, info.utf8.count))<file>", info),
])
func `SAFE-022 a hostile package does not stop the scan`(_: String, table: String, content: String) throws {
    let fixture = try Fixture()
    try fixture.write("a.pkg")
    let file = URL(filePath: fixture.home + "/a.pkg")
    try package(Data("<xar>\(entry(0, info.utf8.count))</xar>".utf8), Data(info.utf8)).write(to: file)
    #expect(try InstallerPackage.contents(of: file.path) == [.init(identifier: "com.example.tool", version: "1")])
    try package(Data(table.utf8), Data(content.utf8)).write(to: file)
    let start = ContinuousClock.now
    #expect(try InstallerPackage.contents(of: file.path) == [])
    #expect(start.duration(to: .now) < .seconds(5))
}

/// Opening a pipe waits for somebody to write into it.
@Test(.timeLimit(.minutes(1))) func `SAFE-022 a pipe with the name of a file does not stop the scan`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.txt")
    for name in ["setup.pkg", "slides.key", "report.pdf"] { mkfifo(fixture.home + "/Downloads/" + name, 0o644) }
    #expect(await fixture.files().all().flatMap(\.items).map(\.name) == ["a.txt"])
    #expect(FileSorter.isSecret(fixture.home + "/Downloads/slides.key"))
    #expect(throws: POSIXError.self) { try FileContent.digest(of: fixture.home + "/Downloads/report.pdf") }
}

@Test func `SAFE-004 an old file that was opened again is no longer valid`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.bin")
    let item = try #require(await fixture.files().all().first).items[0]
    #expect(await fixture.files().isStillValid(item))
    let opened = FileDates(opened: .now, changed: day(100))
    #expect(await !fixture.files(["Downloads/a.bin": opened]).isStillValid(item))
}

// MARK: Duplicates

@Test func `FR-303 the same content is found, the same beginning is not enough`() async throws {
    let fixture = try Fixture()
    let start = String(repeating: "x", count: 70_000)
    try fixture.write("Downloads/a.bin", start + "1", date: .now)
    try fixture.write("Downloads/b.bin", start + "2", date: .now)
    try fixture.write("Desktop/deep/a copy.bin", start + "1", date: .now)
    try fixture.write("Downloads/empty 1", "", date: .now)
    try fixture.write("Downloads/empty 2", "", date: .now)
    try fixture.write("Documents/a.bin", start + "1", date: .now)
    #expect(link(fixture.home + "/Downloads/b.bin", fixture.home + "/Downloads/b link.bin") == 0)
    let findings = await fixture.files().all()
    #expect(findings.count == 1)
    let duplicate = try #require(findings.first)
    #expect(duplicate.items.map { fixture.relative($0.path) } == ["Downloads/a.bin"])
    #expect(duplicate.duplicate.map { fixture.relative($0.kept.path) } == "Desktop/deep/a copy.bin")
    #expect(!duplicate.isPreselected)
}

@Test func `FR-304 one copy always stays, whichever the user keeps`() async throws {
    let fixture = try Fixture()
    for name in ["a", "a (1)", "a (2)"] { try fixture.write("Downloads/\(name).bin", "same", date: .now) }
    let scanner = fixture.files()
    let group = try #require(await scanner.all().first)
    #expect(group.duplicate?.kept.name == "a.bin")
    let other = group.keeping(group.items[0])
    #expect(other.id == group.id)
    #expect(other.duplicate?.kept == group.items[0])
    #expect(Set(other.items.map(\.name)) == Set(["a.bin", group.items[1].name]))
    #expect(other.items.allSatisfy { $0.reason == .duplicate(of: group.items[0].path) })
    for item in group.items { #expect(await scanner.isStillValid(item)) }

    // The copy that has to stay is changed, then gone.
    let kept = try #require(group.duplicate).kept.path
    try Data("semi".utf8).write(to: URL(filePath: kept))
    #expect(await !scanner.isStillValid(group.items[0]))
    try FileManager.default.removeItem(atPath: kept)
    #expect(await !scanner.isStillValid(group.items[0]))
    // Another name of the same file is not a copy.
    #expect(link(group.items[0].path, kept) == 0)
    #expect(await !scanner.isStillValid(group.items[0]))
}

@Test func `FR-305 a clone frees nothing`() async throws {
    let fixture = try Fixture()
    let data = String(repeating: "clone", count: 200_000)
    try fixture.write("Downloads/a.bin", data, date: .now)
    #expect(clonefile(fixture.home + "/Downloads/a.bin", fixture.home + "/Downloads/a copy.bin", 0) == 0)
    let finding = try #require(await fixture.files().all().first)
    #expect(finding.size > 900_000)
    #expect(finding.guaranteedSize == 0)
}

// MARK: Sorting

extension Fixture {
    fileprivate func plan(_ rules: [SortRule] = [], isUkrainian: Bool = false, exclusions: [String] = []) async throws
        -> [String: String]
    {
        let moves = try await FileSorter(
            settings(exclusions: exclusions),
            rules: rules,
            isUkrainian: isUkrainian
        )
        .plan()
        return Dictionary(uniqueKeysWithValues: moves.map { ($0.item.name, relative($0.folder) + "/" + $0.name) })
    }
}

@Test func `FR-321 FR-322 files go to folders by type`() async throws {
    let fixture = try Fixture()
    for name in [
        "a.PNG", "b.pdf", "c.xlsx", "d.zip", "e.dmg", "f.mp3", "g.mp4", "h.swift", "i.json", "j.fig", "k.what",
    ] {
        try fixture.write("Downloads/" + name)
    }
    try fixture.write("Downloads/folder.zip/a.txt")
    #expect(
        try await fixture.plan() == [
            "a.PNG": "Downloads/images/a.PNG", "b.pdf": "Downloads/documents/b.pdf",
            "c.xlsx": "Downloads/documents/c.xlsx", "d.zip": "Downloads/archives/d.zip",
            "e.dmg": "Downloads/installers/e.dmg", "f.mp3": "Downloads/audio/f.mp3", "g.mp4": "Downloads/video/g.mp4",
        ]
    )
    #expect(try await fixture.plan(isUkrainian: true)["a.PNG"] == "Downloads/Зображення/a.PNG")
}

@Test func `FR-321 an existing folder is used in either language and letter case`() async throws {
    let fixture = try Fixture()
    for name in ["a.png", "b.pdf", "c.csv", "h.swift"] { try fixture.write("Downloads/" + name) }
    for name in ["Images", "ДОКУМЕНТИ", "таблиці", "Code"] {
        try FileManager.default.createDirectory(
            atPath: fixture.home + "/Downloads/" + name,
            withIntermediateDirectories: true
        )
    }
    #expect(
        try await fixture.plan() == [
            "a.png": "Downloads/Images/a.png", "b.pdf": "Downloads/ДОКУМЕНТИ/b.pdf",
            "c.csv": "Downloads/таблиці/c.csv", "h.swift": "Downloads/Code/h.swift",
        ]
    )
}

@Test func `FR-323 FR-324 the first matching rule wins over the type`() async throws {
    let fixture = try Fixture()
    for name in ["Invoice-12.pdf", "invoice.png", "talk.m4a", "note.txt"] { try fixture.write("Downloads/" + name) }
    let finance = fixture.home + "/Downloads/Finance"
    let calls = fixture.home + "/Downloads/Calls"
    var rules = [
        SortRule(name: "Off", conditions: [.nameContains("note")], folder: calls, isEnabled: false),
        SortRule(name: "Empty", conditions: [.nameContains(" ")], folder: calls),
        SortRule(name: "Nothing", conditions: [], folder: calls),
        SortRule(name: "Bills", conditions: [.nameContains("invoice"), .fileExtension("pdf, docx")], folder: finance),
        SortRule(name: "All invoices", conditions: [.nameContains("INVOICE")], folder: calls),
        // The files were added just now.
        SortRule(name: "Calls", conditions: [.fileExtension(".m4a"), .olderThan(days: 7)], folder: calls),
    ]
    #expect(
        try await fixture.plan(rules) == [
            "Invoice-12.pdf": "Downloads/Finance/Invoice-12.pdf", "invoice.png": "Downloads/Calls/invoice.png",
            "talk.m4a": "Downloads/audio/talk.m4a", "note.txt": "Downloads/documents/note.txt",
        ]
    )
    rules[5].conditions = [.fileExtension(".m4a"), .olderThan(days: 0)]
    #expect(try await fixture.plan(rules)["talk.m4a"] == "Downloads/Calls/talk.m4a")
}

@Test func `FR-323 a rule knows where the file was downloaded from`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.pdf")
    let sources = try PropertyListEncoder().encode(["https://cdn.example.com/a.pdf", "https://bank.example.com/"])
    let result = sources.withUnsafeBytes {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        return setxattr(fixture.home + "/Downloads/a.pdf", name, $0.baseAddress, $0.count, 0, 0)
    }
    #expect(result == 0)
    func plan(_ text: String) async throws -> String? {
        let folder = fixture.home + "/Downloads/Bank"
        return try await fixture.plan([SortRule(name: "Bank", conditions: [.downloadedFrom(text)], folder: folder)])[
            "a.pdf"
        ]
    }
    #expect(try await plan("Bank.example") == "Downloads/Bank/a.pdf")
    #expect(try await plan("other.example") == "Downloads/documents/a.pdf")
}

@Test func `FR-325 a rule cannot send files to a protected place`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.pdf")
    try fixture.write(".ssh/config")
    try fixture.write("Documents/keep/x")
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Documents/link",
        withDestinationPath: fixture.home + "/.ssh"
    )
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Downloads/link",
        withDestinationPath: fixture.home + "/.ssh"
    )
    let settings = fixture.settings(exclusions: ["Documents/keep", "Downloads/keep"].map { fixture.home + "/" + $0 })
    for folder in [
        ".ssh", ".new", "Library/Mail", "Library/New", "Downloads", "Documents/link", "Documents/link/deep",
        "Documents/keep", "Documents/keep/deep", "Downloads/a.pdf", "Downloads/link", "Downloads/link/deep",
        "Downloads/keep", "Documents", "Documents/New", "Desktop", "Downloads2/x", "Downloads/x/../../Documents/x",
    ] {
        #expect(FileSorter.accepts(fixture.home + "/" + folder, settings) == nil, "\(folder)")
        let rule = SortRule(name: "Bad", conditions: [.fileExtension("pdf")], folder: fixture.home + "/" + folder)
        #expect(try await FileSorter(settings, rules: [rule], isUkrainian: false).plan().isEmpty, "\(folder)")
    }
    for folder in ["/", "/tmp", "/Volumes/Other/x", "", "relative"] {
        #expect(FileSorter.accepts(folder, settings) == nil, "\(folder)")
    }
    let new = fixture.home + "/Downloads/New/Deep"
    #expect(FileSorter.accepts(new, settings) == new)
}

@Test func `FR-327 the plan shows the new name when the old one is taken`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.pdf")
    try fixture.write("Downloads/documents/a.pdf")
    #expect(try await fixture.plan() == ["a.pdf": "Downloads/documents/a 2.pdf"])
}

@Test func `FR-307 FR-328 unfinished, open and fresh files stay`() async throws {
    let fixture = try Fixture()
    for name in [
        "a.pdf.crdownload", "b.zip.download", "c.zip.part", "c.zip", "d.zip.partial", ".hidden.pdf", "open.pdf",
        "secret.key", "deck.key",
    ] { try fixture.write("Downloads/" + name) }
    try fixture.write("Downloads/deck.key", "PK\u{3}\u{4}")
    try fixture.write("Downloads/new.pdf", date: .now)
    let file = try #require(FileHandle(forWritingAtPath: fixture.home + "/Downloads/open.pdf"))
    defer { try? file.close() }
    let now = Date.now + 120
    let path = fixture.home + "/Downloads/"
    // The files of this test are new, so the clock is moved. This process does not see its own open files.
    let writer = Process()
    writer.executableURL = URL(filePath: "/usr/bin/tail")
    writer.arguments = ["-f", "/dev/null"]
    writer.standardOutput = file
    try writer.run()
    defer { writer.terminate() }
    try await Task.sleep(for: .milliseconds(200))
    let moves = try await FileSorter(fixture.settings(), rules: [], isUkrainian: false, now: now).plan()
    #expect(moves.map(\.item.name) == ["deck.key", "new.pdf"])
    #expect(!FileSorter.isReady(path + "new.pdf", RunningProcesses()))
}

@Test func `FR-321 FR-325 without a usable folder for its type a file stays`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.pdf")
    try fixture.write("Downloads/b.png")
    // A file has the name of the folder.
    try fixture.write("Downloads/images")
    #expect(try await fixture.plan() == ["a.pdf": "Downloads/documents/a.pdf"])
    let settings = ScanSettings(
        home: fixture.home,
        projectFolders: [],
        thresholds: Thresholds(),
        places: .current(home: fixture.home, exclusions: [fixture.home + "/Downloads/documents"])
    )
    #expect(try await FileSorter(settings, rules: [], isUkrainian: false).plan().isEmpty)
}

@Test func `PERF-009 a scan works below what the user does`() async throws {
    let fixture = try Fixture()
    try fixture.write("Downloads/a.bin")
    let priorities = Mutex<[TaskPriority]>([])
    let scanner = FilesScanner(
        fixture.settings(),
        dates: { path in
            priorities.withLock { $0.append(Task.currentPriority) }
            return FileDates(of: path)
        }
    )
    await Task(priority: .userInitiated) { for await _ in scanner.scan() {} }.value
    let seen = priorities.withLock { $0 }
    #expect(!seen.isEmpty && seen.allSatisfy { $0 == .utility })
}
