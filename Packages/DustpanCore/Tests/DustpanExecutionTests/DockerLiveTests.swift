import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

/// Asks the real Docker. Removes only what it has made itself, with the label `dustpan.test`.
/// `DUSTPAN_DOCKER_LIVE=1 swift test --filter DockerLive`
@Test(.enabled(if: ProcessInfo.processInfo.environment["DUSTPAN_DOCKER_LIVE"] == "1"))
func `DockerLive FR-209 FR-210 FR-211 images, containers and volumes made by the test go away`() async throws {
    let docker = try #require(Docker.installed)
    guard case .ready(let context) = docker.state() else {
        Issue.record("Docker isn't running")
        return
    }
    func run(_ arguments: String...) throws -> String {
        String(decoding: try docker.ask(context, arguments), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let fixture = try Fixture()
    let name = "dustpan-test-\(UUID().uuidString.lowercased())"
    let label = "dustpan.test=1"
    // Imported, not built: a build would push the user's own records out of the build history.
    func addImage(_ text: String, _ tag: String) throws -> String {
        try Data(text.utf8).write(to: URL(filePath: fixture.root + "/" + text))
        let archive = fixture.root + "/\(text).tar"
        _ = try Command("/usr/bin/tar").run(["-cf", archive, "-C", fixture.root, text])
        return try run("import", "--change", "LABEL \(label)", archive, tag)
    }
    let before = try docker.content(context: context)
    let untagged = try addImage("one", name + ":a")
    let tagged = try addImage("two", name + ":a")
    _ = try run("tag", name + ":a", name + ":b")
    let used = try addImage("three", name + ":used")
    let container = try run("container", "create", "--label", label, "-v", "/data", name + ":used", "/x")
    _ = try run("volume", "create", "--label", label, name)

    let content = try docker.content(context: context)
    let known = Set(before.items.map(\.id))
    let mount = "{{range .Mounts}}{{.Name}}{{end}}"
    let anonymous = try run("container", "inspect", "--format", mount, container)
    // By the IDs from above, never by "what is new": the user may be working with Docker right now.
    let made = [untagged, tagged, used, container, name, anonymous]
    var own = content.items.filter { made.contains($0.id) && !known.contains($0.id) && $0.kind != .buildCache }
    #expect(own.first { $0.id == tagged }?.tags == [name + ":a", name + ":b"])
    #expect(own.first { $0.id == untagged }?.name == "")
    #expect(own.first { $0.id == used }?.isInUse == true)
    #expect(own.first { $0.kind == .volume && $0.isAnonymous }?.isInUse == true)
    #expect(own.first { $0.id == container }?.isInUse == false)
    #expect(own.first { $0.id == name }?.mountPoint?.hasSuffix("/\(name)/_data") == true)
    try #require(own.count == 6)

    let home = fixture.home
    let executor = try Executor(
        .init(
            home: home,
            trashFolders: [fixture.trash],
            database: fixture.database,
            isDryRun: false,
            places: { .current(home: home) },
            isStillValid: { _ in false }
        ),
        mutator: LiveMutator(),
        docker: docker
    )
    // Used ones stay until their container is gone.
    own.sort { ($0.isInUse ? 0 : 1, $0.id) < ($1.isInUse ? 0 : 1, $1.id) }
    let first = try await executor.removeFromDocker(own, context: context)
    #expect(first.lines.prefix(2).allSatisfy { $0.outcome == .skipped(.inUse) })
    #expect(first.lines.dropFirst(2).allSatisfy { $0.outcome == .done })
    let second = try await executor.removeFromDocker(Array(own.prefix(2)), context: context)
    #expect(second.lines.map(\.outcome) == [.done, .done])
    let after = try docker.content(context: context)
    #expect(Set(after.items.map(\.id)).isDisjoint(with: made))
}
