import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

@Test func `The demo has something of every kind`() async throws {
    let fixture = try Fixture()
    try DemoHome.make(at: fixture.home)
    let scanner = DevelopmentScanner(
        ScanSettings(
            home: fixture.home,
            projectFolders: [fixture.home + "/Work"],
            thresholds: Thresholds(),
            places: .current(home: fixture.home, allowed: Cache.allCases.map(\.path))
        )
    )
    var findings: [Finding] = []
    for await case .finding(let finding) in scanner.scan() { findings.append(finding) }
    let worktrees = findings.filter { $0.kind == .worktree }.sorted { $0.name < $1.name }
    #expect(
        worktrees.map(\.name) == [
            "api-gateway / feat-billing", "mobile-app / new-onboarding", "web-client / fix-login",
        ]
    )
    #expect(worktrees.map(\.blockers) == [[], [.unpushedCommits(3)], []])
    #expect(worktrees[0].worktree?.ignoredFiles == [".env.local"])
    #expect(findings.filter { $0.kind == .nodeModules && $0.canBeRemoved }.count == 3)
    #expect(findings.filter { $0.kind == .cache }.count == 3)
}
