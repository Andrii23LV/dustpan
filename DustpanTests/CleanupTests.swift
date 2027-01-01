import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// One cleanup of three sections on the demo home: real moves inside a temporary folder.
@MainActor @Suite(.serialized) struct CleanupTests {
    private struct Demo {
        let workspace: Workspace
        let development: CleaningModel
        let files: CleaningModel
        let apps: CleaningModel
        let history: HistoryModel
        let cleanup: Cleanup

        init(pause: Duration = .zero) throws {
            let workspace = try DemoData.start(pause: pause)
            self.workspace = workspace
            development = CleaningModel(workspace)
            files = CleaningModel(workspace, section: .files)
            apps = CleaningModel(workspace, section: .apps)
            history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
            cleanup = Cleanup([development, apps, files])
        }

        func scan() async throws {
            for model in cleanup.models { model.scan() }
            while cleanup.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        }

        func clean() async throws {
            cleanup.clean(with: history)
            #expect(cleanup.isCleaning)
            while cleanup.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        }

        /// One more row in Apps and in both tabs of Files.
        func pickEverywhere() throws -> [Finding] {
            let app = try #require(apps.offered.first)
            let old = try #require(files.offered.first { $0.duplicate == nil && $0.kind == .file })
            let group = try #require(files.offered.first { $0.duplicate != nil })
            apps.toggle(app)
            files.toggle(old)
            files.toggle(group)
            return [app, old, group]
        }

        func exists(_ item: Item) -> Bool { FileManager.default.fileExists(atPath: item.path) }
        func remove() { try? FileManager.default.removeItem(at: workspace.folder) }
    }

    @Test func `FR-610 SAFE-010 only what comes back by itself is marked, and nothing else is offered`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        #expect(!demo.cleanup.hasOffers && !demo.cleanup.canStart(with: demo.history))
        try await demo.scan()
        let picked = demo.cleanup.picked
        #expect(picked.map(\.model.section) == [.development])
        #expect(Set(picked[0].rows.map(\.id)) == Set(demo.development.chosen.map(\.id)))

        let offered = demo.cleanup.models.flatMap(\.offered)
        #expect(offered.allSatisfy { $0.canBeRemoved && $0.owner == nil && $0.reason != .launchUnknown })
        // Otherwise the checks above prove nothing.
        #expect(demo.apps.findings.contains { $0.owner != nil })
        #expect(demo.development.findings.contains { !$0.canBeRemoved })

        // Without a date an app may be picked in its section, but nobody suggests it (FR-401).
        let path = demo.workspace.saved("apps")
        var saved = try JSONDecoder().decode(CleaningModel.SavedResult.self, from: Data(contentsOf: path))
        let app = try #require(demo.apps.offered.first)
        let index = try #require(saved.findings.firstIndex { $0.id == app.id })
        saved.findings[index].items[0].reason = .launchUnknown
        try JSONEncoder().encode(saved).write(to: path)
        let apps = CleaningModel(demo.workspace, section: .apps)
        let unknown = try #require(apps.findings.first { $0.id == app.id })
        apps.toggle(unknown)
        #expect(apps.chosen.map(\.id) == [app.id] && !apps.offered.contains { $0.id == app.id })
        #expect(Cleanup([apps]).picked.isEmpty)
    }

    @Test func `FR-610 three sections are cleaned as one operation, and one action puts everything back`() async throws
    {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        _ = try demo.pickEverywhere()
        let app = try #require(demo.apps.offered.first { !demo.apps.leftovers(of: $0).isEmpty })
        let leftover = demo.apps.leftovers(of: app)[0]
        demo.apps.toggle(leftover)
        let rows = demo.cleanup.picked.flatMap(\.rows)
        #expect(rows.contains { $0.id == leftover.id }, "Picked in Apps, so it goes with its app")
        let marked = demo.cleanup.models.map(\.selected)
        try await demo.clean()

        let summary = try #require(demo.cleanup.summary)
        #expect(summary.moved.count == rows.count && summary.total == rows.count && demo.cleanup.failures == 0)
        #expect(Set(summary.moved.map(\.id)) == Set(rows.map(\.id)))
        #expect(demo.history.operations.count == 1)
        #expect(rows.flatMap(\.items).allSatisfy { !demo.exists($0) })
        let gone = Set(rows.map(\.id))
        for (model, marked) in zip(demo.cleanup.models, marked) {
            #expect(model.findings.allSatisfy { !gone.contains($0.id) } && !model.isCleaning)
            #expect(model.summary?.moved.count == rows.count { marked.contains($0.id) })
            #expect(model.summary?.operation == nil, "A section must not put back what belongs to the others")
        }

        let last = try #require(demo.history.undoable(summary.operation))
        await demo.history.restore(last.entries)
        for model in demo.cleanup.models { model.refresh(from: demo.history.operations) }
        #expect(rows.flatMap(\.items).allSatisfy(demo.exists))
        #expect(demo.cleanup.models.allSatisfy { $0.summary == nil })
        #expect(demo.history.undoable(summary.operation) == nil)
    }

    @Test func `FR-610 ERR-001 what fails stays in its own section with the reason`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let old = try demo.pickEverywhere()[1]
        let rows = demo.cleanup.picked.flatMap(\.rows)
        try Data("changed after the scan".utf8).write(to: URL(filePath: old.items[0].path))
        try await demo.clean()
        #expect(demo.cleanup.summary?.moved.count == rows.count - 1 && demo.cleanup.summary?.total == rows.count)
        #expect(demo.cleanup.failures == 1 && demo.files.failures.keys.first == old.id)
        #expect(demo.exists(old.items[0]) && demo.files.findings.contains { $0.id == old.id })
        #expect(demo.apps.failures.isEmpty && demo.development.failures.isEmpty)
    }

    @Test func `FR-610 the result counts only its own failures and leaves after the next action`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let old = try #require(demo.files.offered.first { $0.duplicate == nil && $0.kind == .file })
        let content = try Data(contentsOf: URL(filePath: old.items[0].path))
        for model in demo.cleanup.models { model.selected = [] }
        demo.files.toggle(old)
        try Data("changed after the scan".utf8).write(to: URL(filePath: old.items[0].path))
        try await demo.clean()
        #expect(demo.cleanup.result(in: demo.history)?.moved.isEmpty == true && demo.cleanup.failures == 1)

        // Files has a failure, but this time only Apps takes part.
        demo.files.toggle(old)
        demo.apps.toggle(try #require(demo.apps.offered.first))
        try await demo.clean()
        #expect(demo.files.failures.count == 1 && demo.cleanup.failures == 0)
        let result = try #require(demo.cleanup.result(in: demo.history))
        #expect(result.moved.count == 1)

        // Something else is newer now.
        try content.write(to: URL(filePath: old.items[0].path))
        let cache = try #require(demo.development.offered.first { $0.isPreselected })
        demo.development.toggle(cache)
        demo.development.clean(with: demo.history)
        while demo.development.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(demo.cleanup.result(in: demo.history) == nil)
    }

    @Test func `FR-610 FR-003 what lies inside a removed folder leaves its own section too`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let folder = try #require(demo.files.offered.first { $0.kind == .folder })
        // Development saw a project in that folder of Downloads.
        let path = demo.workspace.saved("development")
        var saved = try JSONDecoder().decode(CleaningModel.SavedResult.self, from: Data(contentsOf: path))
        let index = try #require(saved.findings.firstIndex { $0.kind == .nodeModules })
        var item = saved.findings[index].items[0]
        item.path = folder.items[0].path + "/site/node_modules"
        let nested = Finding(name: "site / node_modules", items: [item])
        saved.findings = [nested]
        try JSONEncoder().encode(saved).write(to: path)
        let development = CleaningModel(demo.workspace)
        let cleanup = Cleanup([development, demo.files])
        #expect(development.selected == [nested.id])
        demo.files.toggle(folder)
        #expect(cleanup.picked.flatMap(\.rows).map(\.id) == [folder.id], "It goes with the folder")
        cleanup.clean(with: demo.history)
        while cleanup.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(cleanup.failures == 0 && development.findings.isEmpty && development.selected.isEmpty)
        #expect(CleaningModel(demo.workspace).findings.isEmpty, "Also after a restart")
    }

    @Test func `FR-610 FR-010 sections cannot change the marks under the open sheet`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let marked = demo.development.selected
        demo.cleanup.isConfirming = true
        #expect(demo.cleanup.models.allSatisfy { !$0.canSelectAll && !$0.canDeselectAll })
        demo.development.selectAll()
        demo.development.deselectAll()
        #expect(demo.development.selected == marked)
        demo.cleanup.isConfirming = false
        #expect(demo.development.canSelectAll)
    }

    @Test func `FR-610 FR-701 a stopped cleanup leaves the rest where it was`() async throws {
        let demo = try Demo(pause: .milliseconds(200))
        defer { demo.remove() }
        try await demo.scan()
        _ = try demo.pickEverywhere()
        let rows = demo.cleanup.picked.flatMap(\.rows)
        demo.cleanup.clean(with: demo.history)
        while demo.cleanup.progress?.completed ?? 0 < 1 { try await Task.sleep(for: .milliseconds(5)) }
        demo.cleanup.stop()
        while demo.cleanup.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        let moved = try #require(demo.cleanup.summary).moved
        #expect(!moved.isEmpty && moved.count < rows.count && demo.cleanup.failures == 0)
        let gone = Set(moved.map(\.id))
        for row in rows { #expect(row.items.allSatisfy { demo.exists($0) != gone.contains(row.id) }, "\(row.id)") }
        #expect(demo.cleanup.models.allSatisfy { !$0.isCleaning })
    }

    @Test func `FR-610 FR-304 an old file with copies is offered once, so one copy always stays`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let names = ["contract-scan.pdf", "contract-scan (1).pdf", "contract-scan (2).pdf"]
        for name in names {
            let path = demo.workspace.home + "/Downloads/" + name
            try FileManager.default.setAttributes(
                [.modificationDate: Date.now - 200 * 86_400],
                ofItemAtPath: path
            )
        }
        try await demo.scan()
        func isCopy(_ finding: Finding) -> Bool { finding.copies.contains { names.contains($0.name) } }
        #expect(demo.files.rows.filter(isCopy).count == 3, "All of them are old")
        #expect(demo.files.offered.filter(isCopy).map { $0.duplicate != nil } == [true])
        for finding in demo.files.offered { demo.files.toggle(finding) }
        // A mark from the tab with old files is not taken either: the sheet does not show that row.
        demo.files.toggle(try #require(demo.files.rows.first(where: isCopy)))
        try await demo.clean()
        #expect(demo.cleanup.failures == 0)
        #expect(names.count { FileManager.default.fileExists(atPath: demo.workspace.home + "/Downloads/" + $0) } == 1)
    }

    @Test func `FR-610 a scan closes the sheet and drops the old result`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        try await demo.clean()
        demo.cleanup.isConfirming = true
        demo.cleanup.scanStarted()
        #expect(!demo.cleanup.isConfirming && demo.cleanup.summary == nil)
    }
}
