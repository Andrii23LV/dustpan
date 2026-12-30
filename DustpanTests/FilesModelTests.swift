import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// Files, apps and sorting on the demo home: real moves inside a temporary folder.
@Suite(.serialized) struct FilesModelTests {
    private struct Demo {
        let workspace: Workspace
        let files: CleaningModel
        let apps: CleaningModel
        let sorting: SortingModel
        let history: HistoryModel

        init() throws {
            let workspace = try DemoData.start(pause: .zero)
            self.workspace = workspace
            files = CleaningModel(workspace, section: .files)
            apps = CleaningModel(workspace, section: .apps)
            sorting = SortingModel(workspace)
            history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        }

        func scan(_ model: CleaningModel) async throws {
            model.scan()
            while model.isScanning { try await Task.sleep(for: .milliseconds(5)) }
        }

        func clean(_ model: CleaningModel) async throws {
            model.clean(with: history)
            while model.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        }

        func plan() async throws {
            sorting.plan()
            while sorting.isPlanning { try await Task.sleep(for: .milliseconds(5)) }
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: workspace.home + "/" + path) }
        func remove() { try? FileManager.default.removeItem(at: workspace.folder) }
    }

    @Test func `FR-302 FR-303 FR-308 old files and duplicates are separate lists without a selection`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        #expect(demo.files.selected.isEmpty)
        #expect(
            demo.files.rows.map(\.name) == [
                "demo-recording.mov", "dataset-export.csv", "phone-backup.zip", "Blender-5.1-arm64.dmg",
            ]
        )
        demo.files.rows.forEach(demo.files.toggle)
        #expect(demo.files.chosen.count == 4)
        demo.files.group = .duplicates
        #expect(demo.files.rows.map(\.name) == ["workshop.mp4", "contract-scan.pdf"])
        #expect(demo.files.chosen.isEmpty, "The action takes only what the user sees")
    }

    @Test func `FR-304 the copy the user keeps stays, the others go and come back`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        demo.files.group = .duplicates
        let group = try #require(demo.files.rows.last)
        let kept = try #require(group.items.last)
        demo.files.keep(kept, in: group)
        demo.files.toggle(group)
        try await demo.clean(demo.files)
        #expect(demo.files.summary?.moved.count == 1 && demo.files.failures.isEmpty)
        #expect(demo.exists("Downloads/" + kept.name))
        let names = ["contract-scan.pdf", "contract-scan (1).pdf", "contract-scan (2).pdf"]
        #expect(names.filter { demo.exists("Downloads/" + $0) } == [kept.name])

        await demo.history.restore(try #require(demo.history.lastUndoable).entries)
        demo.files.refresh(from: demo.history.operations)
        #expect(names.allSatisfy { demo.exists("Downloads/" + $0) })
        #expect(demo.files.rows.last?.duplicate?.kept.path == kept.path)
    }

    @Test func `FR-304 when the kept copy goes as an old file, another one stays instead`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let old = Date.now - 200 * 86_400
        let names = ["contract-scan.pdf", "contract-scan (1).pdf", "contract-scan (2).pdf"]
        for name in names {
            let path = demo.workspace.home + "/Downloads/" + name
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path)
        }
        try await demo.scan(demo.files)
        demo.files.toggle(try #require(demo.files.rows.first { $0.name == "contract-scan.pdf" }))
        try await demo.clean(demo.files)
        demo.files.group = .duplicates
        let group = try #require(demo.files.rows.last)
        #expect(group.items.count == 1)
        #expect(group.duplicate?.kept.name != "contract-scan.pdf")
        demo.files.toggle(group)
        try await demo.clean(demo.files)
        #expect(names.count { demo.exists("Downloads/" + $0) } == 1)
    }

    @Test func `FR-003 a file in both lists counts once`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let before = demo.files.removableSize
        #expect(before == demo.files.removable.totalSize)
        let path = demo.workspace.home + "/Downloads/workshop.mp4"
        let old = Date.now - 200 * 86_400
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path)
        try await demo.scan(demo.files)
        #expect(demo.files.removable.count == 7)
        #expect(demo.files.removableSize == before)
    }

    @Test func `FR-401 FR-402 FR-430 apps, their leftovers and what blocks them`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        #expect(demo.apps.rows.map(\.name) == ["Blender", "Postman", "Unity Hub", "Terminal Pro"])
        #expect(demo.apps.rows.last?.blockers == [.backgroundItem])
        #expect(demo.apps.selected.isEmpty)
        let hub = try #require(demo.apps.rows.first { $0.name == "Unity Hub" })
        #expect(hub.app?.cask == "unity-hub")
        #expect(demo.apps.leftovers(of: hub).map(\.name) == ["Application Support", "Caches"])
    }

    @Test func `FR-401 apps without a date are not in the sum`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        let all = demo.apps.removableSize
        #expect(all == demo.apps.removable.totalSize)
        let hub = try #require(demo.apps.rows.first { $0.name == "Unity Hub" })
        let rest = all - hub.size - demo.apps.leftovers(of: hub).totalSize
        let file = demo.workspace.folder.appending(path: "last-apps.json")
        var saved = try JSONDecoder().decode(CleaningModel.SavedResult.self, from: Data(contentsOf: file))
        let index = try #require(saved.findings.firstIndex { $0.id == hub.id })
        saved.findings[index].items[0].reason = .launchUnknown
        try JSONEncoder().encode(saved).write(to: file)
        let model = CleaningModel(demo.workspace, section: .apps)
        #expect(model.removable.count == demo.apps.removable.count, "It can still be picked")
        #expect(model.removableSize == rest)
    }

    @Test func `FR-431 a leftover goes only together with its app`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        let hub = try #require(demo.apps.rows.first { $0.name == "Unity Hub" })
        let leftover = demo.apps.leftovers(of: hub)[1]
        demo.apps.toggle(leftover)
        #expect(demo.apps.chosen.map(\.id) == [hub.id, leftover.id], "The app first")
        demo.apps.toggle(hub)
        #expect(demo.apps.selected.isEmpty)
        demo.apps.toggle(leftover)
        try await demo.clean(demo.apps)
        #expect(demo.apps.failures.isEmpty && demo.apps.summary?.moved.count == 2)
        #expect(!demo.exists("Applications/Unity Hub.app") && !demo.exists("Library/Caches/com.example.unityhub"))
        #expect(demo.exists("Library/Application Support/com.example.unityhub/data"))
        #expect(!demo.apps.removable.contains { $0.owner == hub.id }, "Without its app nobody offers the rest")

        await demo.history.restore(try #require(demo.history.lastUndoable).entries)
        demo.apps.refresh(from: demo.history.operations)
        #expect(demo.exists("Applications/Unity Hub.app/Contents/MacOS/run"))
        #expect(demo.exists("Library/Caches/com.example.unityhub/data"))
        #expect(demo.apps.leftovers(of: hub).count == 2)
    }

    @Test func `FR-326 FR-327 FR-329 the shown plan is carried out and undone`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        #expect(demo.sorting.plannedAt == nil && demo.sorting.moves.isEmpty)
        demo.sorting.refresh()
        #expect(!demo.sorting.isPlanning, "FR-009 nothing starts by itself")
        try await demo.plan()
        // Seven samples, the video and the three copies of the contract.
        #expect(demo.sorting.moves.count == 11)
        let logo = try #require(demo.sorting.moves.first { $0.item.name == "logo-final.svg" })
        #expect(logo.name == "logo-final 2.svg" && logo.folder.hasSuffix("/Downloads/images"))
        demo.sorting.sort(with: demo.history)
        while demo.sorting.isSorting || demo.sorting.isPlanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(demo.sorting.summary?.moved == 11 && demo.sorting.failures.isEmpty)
        #expect(demo.sorting.moves.isEmpty)
        #expect(demo.exists("Downloads/images/logo-final 2.svg") && !demo.exists("Downloads/logo-final.svg"))

        await demo.history.restore(try #require(demo.history.lastUndoable).entries)
        demo.sorting.refresh(from: demo.history.operations)
        while demo.sorting.isPlanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(demo.sorting.moves.count == 11 && demo.sorting.summary == nil)
        #expect(demo.exists("Downloads/logo-final.svg"))
    }

    @Test func `FR-323 FR-325 a rule of the user is used and checked`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let folder = demo.workspace.home + "/Documents/Finance"
        let rule = SortRule(name: "Bills", conditions: [.nameContains("invoice")], folder: folder)
        #expect(await demo.sorting.count(for: rule) == 2)
        #expect(demo.sorting.accepts(folder) && !demo.sorting.accepts(demo.workspace.home + "/.ssh"))
        demo.files.preferences.sortRules = [rule]
        try await demo.plan()
        #expect(demo.sorting.moves.count { $0.folder == folder && $0.item.reason == .sorted(rule: "Bills") } == 2)
    }

    @Test func `FR-602 rules and thresholds are saved`() throws {
        let name = "dustpan-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = Preferences()
        #expect(PreferencesStore.load(from: defaults) == preferences)
        preferences.thresholds.files = 45
        preferences.includesCloudDrive = true
        preferences.sortRules = [
            SortRule(
                name: "Calls",
                conditions: [.fileExtension("m4a"), .olderThan(days: 7), .downloadedFrom("example.com")],
                folder: "/Users/me/Documents/Calls",
                isEnabled: false
            )
        ]
        PreferencesStore.save(preferences, to: defaults)
        #expect(PreferencesStore.load(from: defaults) == preferences)
    }
}
