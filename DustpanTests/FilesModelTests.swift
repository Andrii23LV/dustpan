import DustpanExecution
import DustpanModel
import DustpanSystem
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
                "design-export", "poster-draft.png", "dataset-export.csv", "phone-backup.zip", "Blender-5.1-arm64.dmg",
            ]
        )
        demo.files.rows.forEach(demo.files.toggle)
        #expect(demo.files.chosen.count == 5)
        demo.files.group = .duplicates
        #expect(demo.files.rows.map(\.name) == ["workshop.mp4", "contract-scan.pdf"])
        // The details never describe a row of the other tab.
        demo.files.focused = demo.files.rows[0].id
        #expect(demo.files.focusedFinding?.name == "workshop.mp4")
        demo.files.group = .oldFiles
        #expect(demo.files.focusedFinding == nil)
        demo.files.group = .duplicates
        #expect(demo.files.chosen.isEmpty, "The action takes only what the user sees")
    }

    @Test func `FR-010 all rows of the open tab are selected and deselected`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let files = demo.files
        #expect(files.canSelectAll && !files.canDeselectAll)
        files.selectAll()
        #expect(files.chosen.count == files.rows.count && !files.canSelectAll && files.canDeselectAll)
        files.group = .duplicates
        #expect(files.chosen.isEmpty, "The other tab is not touched")
        files.selectAll()
        files.deselectAll()
        #expect(files.chosen.isEmpty)
        files.group = .oldFiles
        #expect(files.chosen.count == files.rows.count)
    }

    @Test func `FR-010 SAFE-004 the selection cannot change under an open confirmation or during a scan`() async throws
    {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let files = demo.files
        files.toggle(files.rows[0])
        let chosen = files.chosen
        files.isConfirming = true
        #expect(!files.canSelectAll && !files.canDeselectAll)
        files.selectAll()
        #expect(files.chosen == chosen)
        files.deselectAll()
        #expect(files.chosen == chosen)
        files.isConfirming = false
        files.scan()
        #expect(files.isScanning && !files.canSelectAll && !files.canDeselectAll)
        while files.isScanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(files.canSelectAll)
    }

    @Test func `FR-010 FR-431 only what is on the screen is selected, without leftovers and blocked apps`() async throws
    {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        let apps = demo.apps
        let app = try #require(apps.rows.first { !apps.leftovers(of: $0).isEmpty && $0.canBeRemoved })
        apps.search = app.name
        apps.selectAll()
        #expect(apps.selected == [app.id])
        apps.search = ""
        apps.selectAll()
        #expect(apps.selected == Set(apps.rows.filter(\.canBeRemoved).map(\.id)))
        // What the search hides is deselected too: the action would take it.
        apps.toggle(apps.leftovers(of: app)[0])
        apps.search = app.name
        apps.deselectAll()
        #expect(apps.selected.isEmpty)
    }

    @Test func `PRV-011 PRV-013 PRV-015 the preview follows the list and picks nothing`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let files = demo.files
        let rows = files.rows
        files.preview(rows[0])
        #expect(files.previewed?.id == rows[0].id && files.previewRequests == 1)
        #expect(!files.canMoveFocus(by: -1) && files.canMoveFocus(by: 1))
        files.moveFocus(by: -1)
        #expect(files.focused == rows[0].id, "The first row")
        for row in rows.dropFirst() {
            files.moveFocus(by: 1)
            #expect(files.focused == row.id && files.previewed?.id == row.id)
        }
        files.moveFocus(by: 1)
        #expect(files.focused == rows.last?.id, "The last row")
        // Another row from its menu is shown, the same one closes the window.
        files.preview(rows[1])
        #expect(files.previewed?.id == rows[1].id && files.previewRequests == 2, "The window comes to the front")
        files.preview(rows[1])
        #expect(files.previewed == nil && files.previewRequests == 2 && files.focused == rows[1].id)
        #expect(files.selected.isEmpty)
        // The other tab has no such row.
        files.preview(rows[1])
        files.group = .duplicates
        #expect(files.previewed == nil)
    }

    @Test func `FR-013 files are found by name and folder, only on the open tab`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let files = demo.files
        let (all, home) = (files.rows, demo.workspace.home)
        let file = try #require(all.first { $0.canBeRemoved })
        files.search = file.name.uppercased()
        #expect(files.shownRows.contains { $0.id == file.id } && files.shownRows.count < all.count)
        #expect(files.shownRows.allSatisfy { $0.duplicate == nil }, "The other tab stays closed")
        #expect(files.rows == all, "The section is not empty because of a search")
        files.selectAll()
        #expect(files.selected == Set(files.shownRows.filter(\.canBeRemoved).map(\.id)))
        let folder = (file.id as NSString).deletingLastPathComponent
        files.search = folder.shortened(home: home)
        #expect(files.shownRows.contains { $0.id == file.id })
        files.search = home
        #expect(files.shownRows.isEmpty, "The home folder is in every path and on no screen")

        files.group = .duplicates
        let copies = try #require(files.rows.first)
        let kept = try #require(copies.duplicate?.kept)
        files.search = kept.path.shortened(home: home)
        #expect(files.shownRows.contains { $0.id == copies.id }, "The copy that stays is on the screen too")
    }

    @Test func `FR-013 apps are found by name and not by their folder`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        demo.apps.search = "/Applications"
        #expect(demo.apps.shownRows.isEmpty)
    }

    @Test func `PRV-011 the arrows go only through what the search left`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.apps)
        let names = demo.apps.shownRows.map(\.name)
        try #require(names.count > 1)
        demo.apps.preview(demo.apps.shownRows[0])
        demo.apps.search = names[1]
        #expect(demo.apps.previewed == nil, "Its row is not on the screen")
        #expect(demo.apps.shownRows.map(\.name) == [names[1]])
        demo.apps.focused = demo.apps.shownRows[0].id
        demo.apps.moveFocus(by: -1)
        #expect(demo.apps.focusedFinding?.name == names[1])
    }

    @Test func `PRV-SAFE-010 the preview closes before the cleaning starts`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        let row = demo.files.rows[0]
        demo.files.preview(row)
        demo.files.toggle(row)
        demo.files.clean(with: demo.history)
        #expect(demo.files.isCleaning && !demo.files.isPreviewing && demo.exists("Desktop/poster-draft.png"))
        demo.files.preview(row)
        #expect(!demo.files.isPreviewing, "Not during the cleaning either")
        while demo.files.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test(arguments: [2, 3, 25])
    func `PRV-020 PRV-021 PRV-023 the panel lists the copies and always the one that stays`(count: Int) {
        let items = (10..<10 + count).map { number in
            Item(
                kind: .file,
                path: "/copies/\(number).pdf",
                size: 1,
                guaranteedSize: 1,
                identity: FileIdentity(volumeID: 1, fileID: UInt64(number), size: 1, modifiedAt: .now),
                reason: .duplicate(of: "/copies/10.pdf")
            )
        }
        let group = Finding(name: "10.pdf", items: Array(items.dropFirst()), duplicate: .init(kept: items[0]))
        #expect(group.copies.map(\.path) == items.map(\.path))
        #expect(group.shownCopies().count == min(count, 20))
        let other = group.keeping(group.items[count - 2])
        #expect(other.copies.map(\.path) == group.copies.map(\.path), "The rows do not change places")
        #expect(other.previewID == other.duplicate?.kept.path, "The picture is of the one that stays")
        let shown = other.shownCopies()
        #expect(shown.map(\.path) == shown.map(\.path).sorted(), "Also with one from beyond the limit")
        #expect(shown.dropLast() == other.keeping(group.items[0]).shownCopies().dropLast(), "A click moves nothing")
        #expect(shown.count == min(count, 20) && shown.contains(other.duplicate!.kept))
        #expect(Set(shown).count == shown.count)
    }

    @Test func `PRV-SAFE-004 PRV-040 a copy of a secret stays hidden in the Trash too`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let downloads = demo.workspace.home + "/Downloads/"
        func item(_ name: String, of kept: String) throws -> Item {
            try Data("API_KEY=hidden-value".utf8).write(to: URL(filePath: downloads + name))
            let path = try #require(ResolvedPath.resolve(downloads + name))
            let identity = try FileStatus(path: path).identity
            let reason = Reason.duplicate(of: try #require(ResolvedPath.resolve(downloads + kept)))
            return Item(kind: .file, path: path, size: 1, guaranteedSize: 1, identity: identity, reason: reason)
        }
        for kept in ["credentials.json", "c.txt"] {
            try Data("API_KEY=hidden-value".utf8).write(to: URL(filePath: downloads + kept))
        }
        // The secret name is of the copy that stays, or of another one that went away.
        _ = await demo.history.trash([try item("a.txt", of: "credentials.json")]) { _ in }
        _ = await demo.history.trash([try item("b.txt", of: "c.txt"), try item("id_rsa", of: "c.txt")]) { _ in }
        demo.history.expanded = Set(demo.history.operations.map(\.id))
        for name in ["a.txt", "b.txt"] {
            let entry = try #require(demo.history.shownRows.first { $0.name == name })
            let state = PreviewState(try #require(entry.finding), names: demo.history.names(of: entry), isLarge: true)
            await state.load(scale: 2)
            #expect(state.content == .secret(variables: []), "\(name)")
        }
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
        #expect(demo.files.removable.count == 8)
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

    @Test func `FR-003 PRV-PERF-005 the known sum follows the list and what failed`() async throws {
        let demo = try Demo()
        try await demo.scan(demo.apps)
        let apps = demo.apps
        let hub = try #require(apps.rows.first { $0.name == "Unity Hub" })
        let stuck = try #require(apps.leftovers(of: hub).first)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: stuck.id)
            demo.remove()
        }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stuck.id)
        let all = apps.removableSize
        apps.toggle(hub)
        apps.toggle(stuck)
        try await demo.clean(apps)
        #expect(apps.failures.count == 1 && apps.removableSize < all)
        #expect(apps.removableSize == apps.removable.totalSize, "What failed is still in the list")
        // A new action forgets the failure, and without its app the leftover is not suggested.
        apps.toggle(try #require(apps.rows.first { $0.name == "Blender" }))
        apps.toggle(stuck)
        try await demo.clean(apps)
        #expect(apps.removableSize == apps.removable.totalSize)
        // Only the list changes here.
        let rest = try #require(apps.rows.first { $0.canBeRemoved })
        apps.preferences.exclusions = [rest.id]
        #expect(!apps.findings.contains(rest) && apps.removableSize == apps.removable.totalSize)
    }

    @Test func `PRV-SAFE-006 the content of a previewed file is not kept anywhere`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let mark = "mark-\(UUID().uuidString)"
        let path = demo.workspace.home + "/Downloads/data/dataset-export.csv"
        let date = try #require(FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        try file.write(contentsOf: Data((mark + "\n").utf8))
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        try await demo.scan(demo.files)
        let row = try #require(demo.files.rows.first { $0.id == path })
        for isLarge in [false, true] {
            let state = PreviewState(row, isLarge: isLarge)
            await state.load(scale: 2)
            guard case .text(let text, _, _) = state.content else {
                Issue.record("The file was not shown")
                continue
            }
            #expect(text.contains(mark))
        }
        // The journal, the history and the last result are written after the preview.
        demo.files.toggle(row)
        try await demo.clean(demo.files)
        #expect(!demo.exists("Downloads/data/dataset-export.csv"))
        var checked = 0
        // `home` has the file itself: it stands for the user's folder and the Trash.
        for name in try FileManager.default.contentsOfDirectory(atPath: demo.workspace.folder.path) where name != "home"
        {
            let root = demo.workspace.folder.appending(path: name)
            let inside = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            for case let url as URL in [root] + (inside?.allObjects ?? []) {
                guard let data = try? Data(contentsOf: url) else { continue }
                checked += 1
                #expect(data.range(of: Data(mark.utf8)) == nil, "\(url.lastPathComponent)")
            }
        }
        #expect(checked >= 2, "At least the journal and the last result")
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

        // The bar under the summary starts with what was suggested and what was chosen.
        model.selected = [hub.id]
        model.clean(with: demo.history)
        while model.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        let summary = try #require(model.summary)
        #expect(summary.moved.map(\.id) == [hub.id] && summary.before - summary.size == rest)
    }

    @Test func `the button says what to do first instead of a zero`() {
        #expect([Finding]().actionTitle.key == "Choose What to Clean Up")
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

    private static func age(_ paths: [String], in demo: Demo) throws {
        for path in paths {
            let file = demo.workspace.home + "/Downloads/" + path
            try FileManager.default.setAttributes([.modificationDate: Date.now - 200 * 86_400], ofItemAtPath: file)
        }
    }

    private static let contracts = ["contract-scan.pdf", "contract-scan (1).pdf", "contract-scan (2).pdf"]

    @Test func `FR-304 FR-308 an old file and a group with the same file don't mix`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try Self.age(Self.contracts, in: demo)
        try await demo.scan(demo.files)
        demo.files.group = .duplicates
        let group = try #require(demo.files.rows.last)
        let first = group.items[0]
        demo.files.group = .oldFiles
        demo.files.toggle(try #require(demo.files.rows.first { $0.items[0].path == first.path }))
        demo.files.group = .duplicates
        #expect(demo.files.chosen.isEmpty, "Nobody selected the group")
        demo.files.keep(first, in: group)
        #expect(demo.files.rows.last?.duplicate?.kept.path == first.path)
        demo.files.toggle(try #require(demo.files.rows.last))
        try await demo.clean(demo.files)
        #expect(Self.contracts.filter { demo.exists("Downloads/" + $0) } == [first.name])
    }

    @Test func `FR-304 the last copy is not offered when the others went as old files`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try Self.age(Self.contracts, in: demo)
        try await demo.scan(demo.files)
        demo.files.group = .duplicates
        let group = try #require(demo.files.rows.last)
        let going = [try #require(group.duplicate?.kept.path), group.items[0].path]
        demo.files.group = .oldFiles
        demo.files.rows.filter { going.contains($0.id) }.forEach(demo.files.toggle)
        try await demo.clean(demo.files)
        demo.files.group = .duplicates
        #expect(demo.files.rows.map(\.name) == ["workshop.mp4"])
        #expect(demo.exists("Downloads/" + group.items[1].name))
    }

    @Test func `ERR-001 FR-005 trying again takes only what was confirmed`() async throws {
        let demo = try Demo()
        let locked = demo.workspace.home + "/Desktop/poster-draft.png"
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
            demo.remove()
        }
        try await demo.scan(demo.files)
        demo.files.group = .duplicates
        demo.files.rows.forEach(demo.files.toggle)
        demo.files.group = .oldFiles
        demo.files.toggle(try #require(demo.files.rows.first { $0.id == locked }))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        try await demo.clean(demo.files)
        #expect(demo.files.failures.count == 1)
        demo.files.group = .duplicates
        #expect(demo.files.retried.map(\.id) == [locked])
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
        demo.files.retry(with: demo.history)
        while demo.files.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!demo.exists("Desktop/poster-draft.png") && demo.files.failures.isEmpty)
        #expect(demo.files.rows.count == 2, "The selected duplicates were not confirmed")
        #expect(demo.exists("Downloads/workshop.mp4") && demo.exists("Desktop/Workshop/workshop.mp4"))
    }

    @Test func `FR-005 another copy that stays needs a new confirmation`() async throws {
        let demo = try Demo()
        try await demo.scan(demo.files)
        demo.files.group = .duplicates
        let group = try #require(demo.files.rows.first)
        let locked = group.items[0].path
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
            demo.remove()
        }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        demo.files.toggle(group)
        try await demo.clean(demo.files)
        #expect(demo.files.retried.map(\.id) == [group.id])
        demo.files.keep(group.items[0], in: group)
        #expect(demo.files.retried.isEmpty)
    }

    @Test func `FR-431 trying an app again takes its leftovers that were not started`() async throws {
        let demo = try Demo()
        try await demo.scan(demo.apps)
        let hub = try #require(demo.apps.rows.first { $0.name == "Unity Hub" })
        let app = demo.workspace.home + "/Applications/Unity Hub.app"
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: app)
            demo.remove()
        }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: app)
        let leftovers = demo.apps.leftovers(of: hub)
        leftovers.prefix(1).forEach(demo.apps.toggle)
        try await demo.clean(demo.apps)
        // Selected later, so it has no failure of its own, like one the user stopped before.
        demo.apps.toggle(leftovers[1])
        #expect(demo.apps.retried.map(\.id) == [hub.id] + leftovers.map(\.id))
    }

    @Test func `FR-503 a summary puts back only its own operation`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan(demo.files)
        demo.files.toggle(demo.files.rows[0])
        try await demo.clean(demo.files)
        #expect(demo.history.undoable(demo.files.summary?.operation) != nil)
        try await demo.scan(demo.apps)
        demo.apps.toggle(demo.apps.rows[0])
        try await demo.clean(demo.apps)
        #expect(demo.history.undoable(demo.files.summary?.operation) == nil)
        #expect(demo.history.undoable(demo.apps.summary?.operation) != nil)
        #expect(demo.history.undoable(nil) == nil)
    }

    @Test func `FR-008 an exclusion made in one section protects in all of them`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let folder = demo.workspace.home + "/Documents/Taxes"
        demo.apps.preferences.exclusions = [folder]
        #expect(demo.files.preferences.exclusions == [folder])
        demo.files.preferences.sortRules = [SortRule(name: "x", conditions: [.nameContains("x")], folder: folder)]
        #expect(demo.workspace.preferences.current.exclusions == [folder])
        #expect(demo.apps.preferences.sortRules.count == 1)
    }

    @Test func `FR-401 leftovers of a blocked app are not counted`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        let cache = demo.workspace.home + "/Library/Caches/com.example.terminalpro"
        try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        try Data(count: 5_000_000).write(to: URL(filePath: cache + "/data"))
        try await demo.scan(demo.apps)
        let blocked = try #require(demo.apps.rows.last)
        #expect(!blocked.canBeRemoved && demo.apps.leftovers(of: blocked).count == 1)
        #expect(!demo.apps.removable.contains { $0.owner == blocked.id })
    }

    @Test func `ERR-004 Downloads that can't be read are not called tidy`() async throws {
        let demo = try Demo()
        let downloads = demo.workspace.home + "/Downloads"
        defer {
            chmod(downloads, 0o755)
            demo.remove()
        }
        chmod(downloads, 0)
        try await demo.plan()
        #expect(demo.sorting.isUnreadable && demo.sorting.moves.isEmpty)
        chmod(downloads, 0o755)
        try await demo.plan()
        #expect(!demo.sorting.isUnreadable && demo.sorting.moves.count == 11)
    }

    @Test func `FR-324 the plan follows the rules and the exclusions`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.plan()
        demo.files.preferences.exclusions = [demo.workspace.home + "/Downloads/logo-final.svg"]
        while demo.sorting.isPlanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(demo.sorting.moves.count == 10)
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
        let folder = demo.workspace.home + "/Downloads/Finance"
        let rule = SortRule(name: "Bills", conditions: [.nameContains("invoice")], folder: folder)
        #expect(await demo.sorting.count(for: rule) == 2)
        #expect(demo.sorting.accepts(folder) && !demo.sorting.accepts(demo.workspace.home + "/.ssh"))
        #expect(!demo.sorting.accepts(demo.workspace.home + "/Documents/Finance"))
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
