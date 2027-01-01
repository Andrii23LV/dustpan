import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

/// Everything the scanners say about the demo files, compared with `baseline.txt`.
/// A feature may change only the lines that its description names.
/// To accept a change: `BASELINE=write swift test --filter V0`, then look at the diff.
@Test func `V0 the scanners suggest and block the same as before`() async throws {
    let fixture = try Fixture()
    try DemoHome.make(at: fixture.home)
    let docker = try DemoDocker(at: fixture.root + "/docker")
    try docker.fill()
    // The demo has few things that are blocked.
    for (project, lockfile, days) in [("no-lockfile", nil, 64), ("fresh", "yarn.lock", 3)] as [(String, String?, Int)] {
        let old = Date.now - Double(days) * 86_400
        for path in [lockfile, "package.json", "node_modules/library/index.js"].compactMap(\.self) {
            let url = URL(filePath: fixture.home + "/Work/\(project)/" + path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(repeating: 7, count: 200_000).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
    }
    let settings = ScanSettings(
        home: fixture.home,
        projectFolders: [fixture.home + "/Work"],
        thresholds: Thresholds(),
        places: .current(home: fixture.home, allowed: Cache.allCases.map(\.path))
    )

    var lines: [String] = []
    for (name, events) in [
        ("development", DevelopmentScanner(settings).scan()),
        ("files", FilesScanner.trustingChangeDates(settings, minimumSize: 1_000_000).scan()),
        ("apps", AppsScanner.trustingChangeDates(settings).scan()),
    ] {
        for await event in events {
            switch event {
            case .finding(let finding):
                lines += finding.items.map { item in
                    "\(name) | \(item.kind) | \(item.path) | \(item.size) \(item.guaranteedSize) | \(item.reason)"
                        + " | \(finding.blockers)"
                        + (finding.duplicate.map { " | stays: \($0.kept.path)" } ?? "")
                        + (finding.worktree.map { " | keeps: \($0.ignoredFiles)" } ?? "")
                }
            case .unreadable(let path): lines.append("\(name) | unreadable | \(path)")
            case .checking, .progress: break
            }
        }
    }
    lines += try await FileSorter(settings, rules: [], isUkrainian: false).plan().map {
        "sorting | \($0.item.path) | \($0.folder)/\($0.name) | \($0.item.reason)"
    }
    let (state, content) = await DockerScanner(executable: docker.executable).scan()
    lines.append("docker | \(state)")
    lines += try #require(content).items.map { "docker | \($0.kind) | \($0.name) | \($0.size) \($0.guaranteedSize)" }

    let found = lines.map { $0.replacing(fixture.home, with: "~") }.sorted().joined(separator: "\n") + "\n"
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "baseline.txt")
    if ProcessInfo.processInfo.environment["BASELINE"] == "write" { try Data(found.utf8).write(to: file) }
    let expected = try String(contentsOf: file, encoding: .utf8)
    let (new, old) = (Set(found.split(separator: "\n")), Set(expected.split(separator: "\n")))
    #expect(new.subtracting(old).sorted() == [], "New")
    #expect(old.subtracting(new).sorted() == [], "Gone")
    #expect(found == expected)
}
