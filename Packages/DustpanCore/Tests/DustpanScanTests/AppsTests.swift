import DustpanModel
import Foundation
import Testing

@testable import DustpanScan
@testable import DustpanSystem

extension Fixture {
    fileprivate func app(_ path: String, id: String?) throws {
        let list = id.map { ["CFBundleIdentifier": $0, "CFBundlePackageType": "APPL"] } ?? [:]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        try write("Applications/\(path)/Contents/Info.plist", String(decoding: data, as: UTF8.self))
        try write("Applications/\(path)/Contents/MacOS/run", "binary")
    }

    fileprivate func apps(
        _ launches: [String: Date] = [:],
        isDryRun: Bool = false,
        seesContainers: Bool = true,
        exclusions: [String] = [],
        isLoaded: Bool = true
    ) -> AppsScanner {
        AppsScanner(
            ScanSettings(
                home: home,
                projectFolders: [],
                thresholds: Thresholds(),
                places: .current(home: home, exclusions: exclusions)
            ),
            isDryRun: isDryRun,
            lastUse: { launches[($0 as NSString).lastPathComponent] },
            appFolders: [home + "/Applications"],
            caskrooms: [home + "/Caskroom"],
            launchFolders: [home + "/Library/LaunchAgents"],
            isLoaded: { _, _ in isLoaded },
            seesContainers: seesContainers
        )
    }
}

extension AppsScanner {
    fileprivate func all() async -> [Finding] {
        var findings: [Finding] = []
        for await case .finding(let finding) in scan() { findings.append(finding) }
        return findings
    }
}

private func day(_ days: Int) -> Date { Date.now - Double(days) * 86_400 }

@Test func `FR-400 FR-401 FR-402 FR-403 apps by their last launch`() async throws {
    let fixture = try Fixture()
    try fixture.app("Old.app", id: "com.example.old")
    try fixture.app("Tools/Deep.app", id: nil)
    try fixture.app("Fresh.app", id: "com.example.fresh")
    try fixture.app("Unknown.app", id: "com.example.unknown")
    try fixture.app("Future.app", id: "com.example.future")
    try fixture.app("Apple.app", id: "com.apple.Something")
    try fixture.app("Old.app/Contents/Library/Helper.app", id: "com.example.helper")
    let findings = await fixture.apps([
        "Old.app": day(100), "Deep.app": day(200), "Fresh.app": day(5), "Apple.app": day(300), "Future.app": day(-9),
    ]).all()
    #expect(
        Dictionary(uniqueKeysWithValues: findings.map { ($0.name, $0.reason) }) == [
            "Old": .notLaunched(days: 100), "Deep": .notLaunched(days: 200), "Unknown": .launchUnknown,
        ]
    )
    #expect(findings.allSatisfy { $0.canBeRemoved && !$0.isPreselected && $0.kind == .app })
}

@Test func `FR-402 a running app and one with a background item are blocked`() async throws {
    let fixture = try Fixture()
    for name in ["Running", "Agent", "Helper", "Free"] { try fixture.app("\(name).app", id: "com.example.\(name)") }
    let running = fixture.home + "/Applications/Running.app/Contents/MacOS/run"
    try FileManager.default.removeItem(atPath: running)
    // A copy of a program of macOS is not allowed to run from another place.
    try fixture.write("sleep.c", "#include <unistd.h>\nint main() { sleep(30); }")
    _ = try Command("/usr/bin/xcrun").run(["clang", fixture.home + "/sleep.c", "-o", running])
    let process = Process()
    process.executableURL = URL(filePath: running)
    try process.run()
    defer { process.terminate() }
    func agent(_ list: [String: Any], _ name: String) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        try fixture.write("Library/LaunchAgents/\(name).plist", String(decoding: data, as: UTF8.self))
    }
    let program = fixture.home + "/Applications/Agent.app/Contents/MacOS/run"
    try agent(["Label": "x", "ProgramArguments": [program, "--quiet"]], "a")
    try agent(["Label": "com.example.Helper.updater", "Program": "/usr/bin/true"], "b")
    let launches = Dictionary(
        uniqueKeysWithValues: ["Running", "Agent", "Helper", "Free"].map { ("\($0).app", day(100)) }
    )
    let scanner = fixture.apps(launches)
    let findings = await scanner.all()
    #expect(
        Dictionary(uniqueKeysWithValues: findings.map { ($0.name, $0.blockers) }) == [
            "Running": [.inUse(by: "Running")], "Agent": [.backgroundItem], "Helper": [.backgroundItem], "Free": [],
        ]
    )
    for finding in findings { #expect(await scanner.isStillValid(finding.items[0]) == (finding.name == "Free")) }
    let turnedOff = await fixture.apps(launches, isLoaded: false).all()
    #expect(turnedOff.filter { !$0.canBeRemoved }.map(\.name) == ["Running"], "The file of the item stays")
    #expect(!AppsScanner.isLoaded("com.example.never", isDaemon: false))
    #expect(!AppsScanner.isLoaded("com.example.never", isDaemon: true))
    #expect(AppsScanner.isLoaded("com.apple.Finder", isDaemon: false))
    #expect(AppsScanner.isLoaded("", isDaemon: false), "Without a clear answer it is active")
}

@Test func `FR-405 an app from Homebrew knows its cask`() async throws {
    let fixture = try Fixture()
    try fixture.app("Unity Hub.app", id: "com.example.hub")
    try fixture.app("Other.app", id: "com.example.other")
    try fixture.write("Caskroom/unity-hub/3.1/readme")
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Caskroom/unity-hub/3.1/Unity Hub.app",
        withDestinationPath: fixture.home + "/Applications/Unity Hub.app"
    )
    // Its name would be an option in the command that the user copies (SAFE-012).
    try fixture.write("Caskroom/--force/1/readme")
    try FileManager.default.createSymbolicLink(
        atPath: fixture.home + "/Caskroom/--force/1/Other.app",
        withDestinationPath: fixture.home + "/Applications/Other.app"
    )
    let findings = await fixture.apps().all()
    #expect(findings.map(\.app?.cask) == [nil, "unity-hub"])
}

@Test func `FR-430 FR-431 leftovers are found by the exact bundle ID only`() async throws {
    let fixture = try Fixture()
    try fixture.app("Tool.app", id: "com.example.tool")
    let own = [
        "Application Support/com.example.tool/a", "Caches/com.example.tool/a", "Preferences/com.example.tool.plist",
        "Logs/com.example.tool/a", "Saved Application State/com.example.tool.savedState/a",
        "HTTPStorages/com.example.tool.binarycookies", "WebKit/com.example.tool/a", "Containers/com.example.tool/a",
    ]
    let foreign = [
        "Application Support/com.example.tool2/a", "Application Support/Tool/a", "Caches/com.example.tool.helper/a",
        "Preferences/com.example.plist", "Group Containers/com.example.tool/a", "Mail/com.example.tool/a",
    ]
    for path in own + foreign { try fixture.write("Library/" + path) }
    let findings = await fixture.apps(["Tool.app": day(100)]).all()
    let leftovers = findings.filter { $0.owner != nil }
    #expect(findings.count == 9 && leftovers.count == 8)
    #expect(
        Set(leftovers.map(\.name)) == [
            "Application Support", "Caches", "Preferences", "Logs", "Saved Application State", "HTTPStorages",
            "WebKit", "Containers",
        ]
    )
    #expect(leftovers.allSatisfy { $0.owner == findings[0].id && !$0.isPreselected && $0.canBeRemoved })
    let blind = await fixture.apps(["Tool.app": day(100)], seesContainers: false).all()
    #expect(!blind.contains { $0.name == "Containers" })
}

@Test func `FR-431 leftovers go only after their app, and not when another copy needs them`() async throws {
    let fixture = try Fixture()
    try fixture.app("Tool.app", id: "com.example.tool")
    try fixture.write("Library/Caches/com.example.tool/a")
    let scanner = fixture.apps(["Tool.app": day(100)])
    let leftover = try #require(await scanner.all().first { $0.owner != nil }).items[0]
    #expect(await !scanner.isStillValid(leftover))
    #expect(await fixture.apps(isDryRun: true).isStillValid(leftover))
    try FileManager.default.removeItem(atPath: fixture.home + "/Applications/Tool.app")
    #expect(await scanner.isStillValid(leftover))
    var forged = leftover
    forged.path = fixture.home + "/Library/Caches/com.example.other"
    #expect(await !scanner.isStillValid(forged))
    try fixture.app("Copy/Tool.app", id: "com.example.tool")
    #expect(await !scanner.isStillValid(leftover))
    try fixture.app("Tool.app", id: "com.example.tool")
    #expect(await !scanner.all().contains { $0.owner != nil })
}

@Test func `FR-431 an excluded copy of the app keeps its settings`() async throws {
    let fixture = try Fixture()
    try fixture.app("Tool.app", id: "com.example.tool")
    try fixture.app("Old/Tool.app", id: "com.example.tool")
    try fixture.write("Library/Caches/com.example.tool/a")
    let excluded = fixture.home + "/Applications/Tool.app"
    let scanner = fixture.apps(["Tool.app": day(100)], exclusions: [excluded])
    #expect(await scanner.all().map(\.id) == [fixture.home + "/Applications/Old/Tool.app"])
    let leftover = Item(
        kind: .folder,
        path: fixture.home + "/Library/Caches/com.example.tool",
        size: 0,
        guaranteedSize: 0,
        identity: try FileStatus(path: fixture.home + "/Library/Caches/com.example.tool").identity,
        reason: .leftover(bundleID: "com.example.tool", app: fixture.home + "/Applications/Old/Tool.app")
    )
    try FileManager.default.removeItem(atPath: fixture.home + "/Applications/Old")
    #expect(await !scanner.isStillValid(leftover))
}
