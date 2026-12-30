import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// The whole way on the demo projects: real git, real moves inside a temporary folder.
private struct Demo {
    let workspace: Workspace
    let cleaning: CleaningModel
    let history: HistoryModel

    init(pause: Duration = .zero) throws {
        let workspace = try DemoData.start(pause: pause)
        self.workspace = workspace
        cleaning = CleaningModel(workspace)
        history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
    }

    func scan() async throws {
        cleaning.scan()
        while cleaning.isScanning { try await Task.sleep(for: .milliseconds(5)) }
    }

    func clean() async throws {
        cleaning.clean(with: history)
        while cleaning.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
    }

    func finding(_ name: String) throws -> Finding { try #require(cleaning.findings.first { $0.name == name }) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: workspace.home + "/" + path) }
    func remove() { try? FileManager.default.removeItem(at: workspace.folder) }
}

@Suite(.serialized) struct CleaningModelTests {
    @Test func `SAFE-010 after a scan only node_modules and caches are selected`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        #expect(demo.cleaning.findings.isEmpty && demo.cleaning.scannedAt == nil, "FR-009 nothing starts by itself")
        try await demo.scan()
        #expect(demo.cleaning.isComplete)
        #expect(demo.cleaning.removable.count == 8)
        #expect(demo.cleaning.chosen.count == 6)
        #expect(demo.cleaning.chosen.allSatisfy { $0.kind != .worktree })
        let blocked = try demo.finding("mobile-app / new-onboarding")
        demo.cleaning.toggle(blocked)
        #expect(!demo.cleaning.selected.contains(blocked.id))
    }

    @Test func `FR-109 a worktree goes away and comes back to the list with undo`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        demo.cleaning.toggle(try demo.finding("api-gateway / feat-billing"))
        try await demo.clean()
        let summary = try #require(demo.cleaning.summary)
        #expect(summary.moved.count == 7 && summary.total == 7)
        #expect(demo.cleaning.failures.isEmpty)
        #expect(!demo.exists("Work/worktrees/api-gateway-feat-billing"))
        #expect(demo.cleaning.findings.count == 2)
        #expect(demo.cleaning.progress == nil)

        await demo.history.restore(try #require(demo.history.lastUndoable).entries)
        demo.cleaning.refresh()
        #expect(demo.exists("Work/worktrees/api-gateway-feat-billing/.env.local"))
        #expect(demo.cleaning.findings.count == 9)
        #expect(demo.cleaning.summary == nil)
        #expect(demo.cleaning.chosen.isEmpty, "What was put back is not selected again")
    }

    @Test func `ERR-001 what could not be moved stays with its reason`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let changed = demo.workspace.home + "/Work/landing-2025/node_modules"
        try Data("new".utf8).write(to: URL(filePath: changed + "/new.txt"))
        try await demo.clean()
        let summary = try #require(demo.cleaning.summary)
        #expect(summary.moved.count == 5 && summary.total == 6)
        #expect(demo.cleaning.failures[changed]?.problem == .changed)
        #expect(demo.cleaning.chosen.map(\.id) == [changed], "Still selected")
        #expect(demo.exists("Work/landing-2025/node_modules"))
        #expect(demo.cleaning.needsNewScan)
    }

    @Test func `FR-701 FR-702 progress appears for long work and Stop keeps the rest`() async throws {
        let demo = try Demo(pause: .milliseconds(200))
        defer { demo.remove() }
        try await demo.scan()
        demo.cleaning.clean(with: demo.history)
        while demo.cleaning.progress == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(demo.cleaning.progress?.total == 6)
        demo.cleaning.stop()
        while demo.cleaning.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        let moved = try #require(demo.cleaning.summary).moved.count
        #expect((1..<6).contains(moved))
        #expect(demo.cleaning.chosen.count == 6 - moved)
        #expect(demo.cleaning.failures.isEmpty)
    }

    @Test func `FR-009 the last result is there after a restart`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let next = CleaningModel(demo.workspace)
        #expect(Set(next.findings) == Set(demo.cleaning.findings))
        #expect(next.scannedAt == demo.cleaning.scannedAt)
        #expect(next.selected == demo.cleaning.selected)
    }

    @Test func `FR-602 a threshold changes what is suggested`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        demo.cleaning.preferences.thresholds.projects = 90
        demo.cleaning.preferences.thresholds.worktrees = 90
        try await demo.scan()
        #expect(!demo.cleaning.findings.contains { $0.kind == .nodeModules })
        #expect(demo.cleaning.removable.allSatisfy { $0.kind == .cache })
    }

    @Test func `FR-008 an exclusion hides the row and stops the action`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let finding = try demo.finding("admin-panel / node_modules")
        demo.cleaning.exclude(finding)
        #expect(!demo.cleaning.findings.contains(finding))
        // Even when something asks for it anyway.
        let result = await demo.history.trash(finding.items) { _ in }
        #expect(result?.lines.map(\.outcome) == [.skipped(.protectedPlace)])
        try await demo.scan()
        #expect(!demo.cleaning.findings.contains { $0.id == finding.id })
    }

    @Test func `FR-601 a missing project folder is reported`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        demo.cleaning.preferences.projectFolders?.append("/nowhere/projects")
        try await demo.scan()
        #expect(demo.cleaning.unreadable == ["/nowhere/projects"])
    }
}

@Test func `FR-602 settings survive a restart`() throws {
    let name = "dustpan-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(PreferencesStore.load(from: defaults) == Preferences())
    var preferences = Preferences()
    preferences.projectFolders = ["/a"]
    preferences.exclusions = ["/b"]
    preferences.thresholds.projects = 45
    preferences.thresholds.worktrees = 7
    PreferencesStore.save(preferences, to: defaults)
    #expect(PreferencesStore.load(from: defaults) == preferences)
}
