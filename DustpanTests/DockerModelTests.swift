import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

/// The whole way from the screen's model to the "Docker" of the demo.
@MainActor struct DockerModelTests {
    private struct Demo {
        let workspace: Workspace
        let docker: DockerModel
        let history: HistoryModel

        init() throws {
            let workspace = try DemoData.workspace()
            self.workspace = workspace
            try DemoDocker(at: workspace.folder.appending(path: "docker").path).fill()
            docker = DockerModel(workspace)
            history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        }

        func wait() async throws { while docker.isBusy { try await Task.sleep(for: .milliseconds(10)) } }

        func scan() async throws {
            docker.scan()
            try await wait()
        }

        func delete(_ rows: [DockerModel.Row], context: String = "demo") async throws {
            docker.delete(DockerModel.Confirmation(context: context, rows: rows), with: history)
            try await wait()
        }

        func set(_ file: String) {
            let path = workspace.folder.appending(path: "docker/" + file).path
            FileManager.default.createFile(atPath: path, contents: nil)
        }

        func remove() { try? FileManager.default.removeItem(at: workspace.folder) }
    }

    @Test func `FR-010 FR-205 all rows are selected, but no volume`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        demo.docker.selectAll()
        #expect(demo.docker.selected == Set(demo.docker.rows.map(\.id)) && !demo.docker.canSelectAll)
        #expect(demo.docker.selected.isDisjoint(with: demo.docker.volumes.map(\.id)))
        demo.docker.deselectAll()
        #expect(demo.docker.selected.isEmpty && !demo.docker.canDeselectAll)
    }

    @Test func `FR-013 FR-010 Docker rows are found by what is in them, and only those are selected`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let docker = demo.docker
        let group = try #require(docker.rows.first { $0.id == .stoppedContainers })
        docker.search = group.items[0].title.uppercased()
        #expect(docker.shownRows.contains { $0.id == group.id }, "The group hides the name")
        #expect(docker.shownRows.count < docker.rows.count + docker.volumes.count)
        docker.selectAll()
        #expect(docker.selected == Set(docker.shownRows.map(\.id)).intersection(docker.rows.map(\.id)))
        #expect(!docker.canSelectAll)
        // What the search hides is deselected too: the action would take it.
        docker.search = "nothing like this"
        #expect(docker.shownRows.isEmpty && !docker.canSelectAll && docker.canDeselectAll)
        #expect(docker.hiddenCount == docker.chosen.count)
        docker.deselectAll()
        #expect(docker.selected.isEmpty)
    }

    @Test func `FR-015 Docker rows by size, age and name`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let docker = demo.docker
        let sizes = docker.rows.map(\.size)
        #expect(sizes == sizes.sorted(by: >))
        docker.order = .date
        let days = docker.rows.map { $0.daysUnused ?? -1 }
        #expect(days == days.sorted(by: >) && Set(days).count > 1)
        docker.order = .name
        let names = docker.rows.map(\.title)
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test func `FR-208 nothing is selected after a scan`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        #expect(demo.docker.state == nil)
        try await demo.scan()
        #expect(demo.docker.selected.isEmpty)
        #expect(demo.docker.rows.count == 7 && demo.docker.volumes.count == 4)
        demo.docker.confirmSelection()
        #expect(demo.docker.confirmation == nil)
    }

    @Test func `FR-205 selected rows never include volumes`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        (demo.docker.rows + demo.docker.volumes).forEach(demo.docker.toggle)
        demo.docker.confirmSelection()
        let confirmation = try #require(demo.docker.confirmation)
        #expect(!confirmation.items.contains { $0.kind == .volume })
        #expect(!confirmation.isVolumes)
    }

    @Test func `FR-209 FR-214 the confirmed objects go and stay in the history`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let rows = demo.docker.rows.filter { $0.id == .untaggedImages || $0.title == "node:18" }
        try await demo.delete(rows)
        #expect(demo.docker.summary?.deleted.count == 9)
        #expect(demo.docker.failures.isEmpty)
        #expect(!demo.docker.rows.contains { rows.map(\.id).contains($0.id) })
        #expect(demo.docker.volumes.count == 4)
        let operation = try #require(demo.history.operations.first)
        #expect(operation.status == .irreversible)
        #expect(demo.history.lastUndoable == nil)
        #expect(operation.entries.flatMap { $0.docker?.item.pullReferences ?? [] }.count == 1)
    }

    @Test func `SAFE-011 a refusal stays next to its row`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        demo.set("refuse-volume")
        let row = try #require(demo.docker.volumes.first { $0.title == "uploads" })
        try await demo.delete([row])
        #expect(demo.docker.summary?.deleted.isEmpty == true)
        #expect(demo.docker.volumes.contains { $0.id == row.id })
        guard case .docker(let message) = demo.docker.failures["uploads"]?.problem else {
            Issue.record("No reason")
            return
        }
        #expect(message.contains("in use"))
        #expect(demo.docker.summary?.reason?.problem == .docker(message))
    }

    @Test func `ERR-003 Docker that went off meanwhile is shown, and nothing is recorded`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        demo.set("off")
        try await demo.delete(demo.docker.volumes)
        #expect(demo.docker.state == .notRunning)
        #expect(demo.docker.content == nil)
        #expect(demo.docker.summary?.isUnavailable == true)
        #expect(demo.history.operations.isEmpty && !demo.history.isUnavailable)
        // The last list was true an hour ago and may be again. Nothing goes without a new check.
        let later = DockerModel(demo.workspace)
        #expect(later.content != nil && later.state == nil && later.scannedAt == demo.docker.scannedAt)
    }

    @Test func `FR-201 what was confirmed for one Docker is not deleted from another`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        demo.docker.confirm(demo.docker.volumes)
        #expect(demo.docker.confirmation?.context == "demo")
        try await demo.delete(demo.docker.volumes, context: "other")
        #expect(demo.docker.summary?.isUnavailable == true)
        #expect(demo.docker.volumes.count == 4)
        #expect(demo.history.operations.isEmpty)
    }

    @Test func `FR-009 the last result is there after a restart`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let again = DockerModel(demo.workspace)
        #expect(again.rows == demo.docker.rows && again.removableSize > 0)
        #expect(again.selected.isEmpty)
        #expect(again.state == nil, "Docker may be off by now")
        #expect(again.scannedAt != nil)
    }

    @Test func `FR-012 a group with other objects in it loses its mark, and a stopped scan changes nothing`()
        async throws
    {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let docker = demo.docker
        docker.selectAll()
        let all = docker.selected
        try await demo.scan()
        #expect(docker.selected == all)

        let untagged = try #require(docker.rows.first { $0.id == .untaggedImages }?.items.first)
        let file = "docker/image/\(untagged.id.dropFirst("sha256:".count)).json"
        try FileManager.default.removeItem(at: demo.workspace.folder.appending(path: file))
        let date = docker.scannedAt
        docker.scan()
        docker.stop()
        try await demo.wait()
        #expect(docker.scannedAt == date && docker.selected == all && docker.state != nil)

        try await demo.scan()
        #expect(docker.selected == all.subtracting([.untaggedImages]))
    }

    @Test func `FR-012 what was deleted does not come back when Docker goes off`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let volume = try #require(demo.docker.volumes.first { $0.title == "uploads" })
        try await demo.delete([volume])
        demo.set("off")
        try await demo.scan()
        #expect(demo.docker.content == nil && demo.docker.state == .notRunning)
        let later = DockerModel(demo.workspace)
        #expect(later.content != nil && !later.volumes.contains { $0.id == volume.id })
    }

    @Test func `PRV-010 PRV-013 the preview follows the rows and selects nothing`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let docker = demo.docker
        let rows = docker.rows + docker.volumes
        docker.preview(rows[0])
        #expect(docker.previewed?.id == rows[0].id && docker.previewRequests == 1)
        #expect(!docker.canMoveFocus(by: -1))
        for _ in rows { docker.moveFocus(by: 1) }
        #expect(docker.previewed?.id == rows.last?.id && docker.selected.isEmpty)
        docker.preview(try #require(rows.last))
        #expect(!docker.isPreviewing && docker.focused == rows.last?.id)
        // Return selects a row, but never a volume (FR-205).
        docker.toggle(try #require(rows.last))
        #expect(docker.selected.isEmpty)
        docker.toggle(rows[0])
        #expect(docker.selected == [rows[0].id])
    }

    @Test func `PRV-010 the preview closes before anything is deleted`() async throws {
        let demo = try Demo()
        defer { demo.remove() }
        try await demo.scan()
        let volume = try #require(demo.docker.volumes.first { $0.title == "uploads" })
        demo.docker.preview(volume)
        demo.docker.delete(DockerModel.Confirmation(context: "demo", rows: [volume]), with: demo.history)
        #expect(demo.docker.isDeleting && !demo.docker.isPreviewing)
        demo.docker.preview(volume)
        #expect(!demo.docker.isPreviewing, "Not during the deletion either")
        try await demo.wait()
        #expect(!demo.docker.hasPreview)
    }
}
