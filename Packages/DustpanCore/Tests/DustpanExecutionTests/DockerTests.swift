import DustpanModel
import DustpanScan
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

private struct DockerFixture {
    let fixture: Fixture
    let demo: DemoDocker

    init() throws {
        fixture = try Fixture()
        demo = try DemoDocker(at: fixture.root + "/docker")
    }

    static func ago(_ days: Int) -> Date { .now.addingTimeInterval(-Double(days) * 86_400) }

    func content() async throws -> DockerContent {
        try #require(await DockerScanner(executable: demo.executable).scan().content)
    }

    func executor(isDryRun: Bool = false, hasDocker: Bool = true) throws -> Executor {
        let home = fixture.home
        return try Executor(
            .init(
                home: home,
                trashFolders: [fixture.trash],
                database: fixture.database,
                isDryRun: isDryRun,
                places: { .current(home: home) },
                isStillValid: { _ in false }
            ),
            mutator: isDryRun ? DryRunMutator() : LiveMutator(),
            docker: hasDocker ? Docker(executable: demo.executable) : nil
        )
    }

    func set(_ file: String, _ text: String = "") throws {
        try text.write(toFile: demo.folder + "/" + file, atomically: true, encoding: .utf8)
    }

    /// The app stopped before it wrote down any result.
    func crash(_ content: DockerContent) async throws {
        let executor = try executor(isDryRun: true)
        _ = try await executor.removeFromDocker(content.items, context: content.context)
        try await executor.forgetResults()
    }

    /// Only the commands that change something.
    func removals() throws -> [String] {
        try demo.commands().filter { $0.contains(" rm ") || $0.contains("prune") }
    }
}

// MARK: What is offered

@Test func `FR-202 FR-206 only what no container needs is offered`() async throws {
    let docker = try DockerFixture()
    let used = try docker.demo.addImage(1, tags: ["postgres:16"], size: "731MB", created: DockerFixture.ago(9))
    let stopped = try docker.demo.addImage(2, tags: ["redis:7"], size: "58.8MB", created: DockerFixture.ago(9))
    try docker.demo.addImage(3, tags: ["node:18"], size: "1.1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("data", size: "28.2GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("shop_redis", size: "88MB", created: DockerFixture.ago(9))
    try docker.demo.addContainer(4, name: "db", image: used, status: "running", volumes: ["data"])
    try docker.demo.addContainer(5, name: "cache", image: stopped, finished: DockerFixture.ago(3))

    let content = try await docker.content()
    #expect(content.rows.map(\.id) == [.item("sha256:" + DemoDocker.id(3)), .stoppedContainers])
    #expect(content.volumes.flatMap(\.items).map(\.name) == ["shop_redis"])
    #expect(content.volumes[0].items[0].purpose == "Redis")
    #expect(content.volumes[0].items[0].mountPoint == "/var/lib/docker/volumes/shop_redis/_data")
    #expect(Set(content.inUse.map(\.name)) == ["postgres:16", "redis:7", "db", "data"])
    #expect(content.inUse.first { $0.name == "data" }?.size == 28_200_000_000)
}

@Test(arguments: ["paused", "restarting", "removing"])
func `FR-206 a container that is not stopped cannot be chosen`(status: String) async throws {
    let docker = try DockerFixture()
    try docker.demo.addContainer(1, name: "db", image: "sha256:x", status: status, finished: DockerFixture.ago(3))
    #expect(try await docker.content().rows.isEmpty)
}

@Test func `FR-204 FR-205 FR-217 things without a name share a row`() async throws {
    let docker = try DockerFixture()
    for number in 1...3 {
        try docker.demo.addImage(number, tags: [], size: "1GB", created: DockerFixture.ago(9), digest: false)
        try docker.demo.addContainer(10 + number, name: "c\(number)", image: "sha256:x", size: "2MB (virtual 1GB)")
        let labels = ["com.docker.volume.anonymous": ""]
        try docker.demo.addVolume("v\(number)", size: "266B", created: DockerFixture.ago(9), labels: labels)
    }
    let content = try await docker.content()
    #expect(content.rows.map(\.id) == [.untaggedImages, .stoppedContainers])
    #expect(content.rows.map(\.size) == [3_000_000_000, 6_000_000])
    #expect(content.volumes.map(\.id) == [.unnamedVolumes])
    #expect(content.volumes[0].items.count == 3)
}

@Test func `FR-212 only old and unshared build cache counts`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addCache("a", size: "2GB", used: DockerFixture.ago(31))
    try docker.demo.addCache("b", size: "4GB", used: DockerFixture.ago(29))
    try docker.demo.addCache("c", size: "8GB", used: DockerFixture.ago(90), shared: true)
    try docker.demo.addCache("d", size: "16GB", used: DockerFixture.ago(90), type: "internal")
    #expect(try await docker.content().rows.map(\.size) == [2_000_000_000])
}

@Test func `FR-214 FR-215 only an image that was not built here can be pulled`() async throws {
    let docker = try DockerFixture()
    let own = try docker.demo.addImage(1, tags: ["app:dev"], size: "2GB", created: DockerFixture.ago(9))
    try docker.demo.setBuilt(own)
    let other = try docker.demo.addImage(2, tags: ["node:18"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addImage(3, tags: [], size: "1MB", created: DockerFixture.ago(9), digest: false)
    let items = try await docker.content().rows.flatMap(\.items)
    #expect(items.map(\.isBuiltHere) == [true, false, false])
    #expect(items.map(\.pullReferences) == [[], ["node@" + other], []])
}

// MARK: Removal

@Test func `FR-209 FR-210 FR-212 every kind goes by its own command`() async throws {
    let docker = try DockerFixture()
    let id = DemoDocker.id
    try docker.demo.addImage(1, tags: ["web:1", "web:latest"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addImage(2, tags: [], size: "1GB", created: DockerFixture.ago(9), digest: false)
    let pulled = "tool@sha256:" + id(3)
    try docker.demo.addImage(3, tags: [pulled], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addContainer(4, name: "old", image: "sha256:x", finished: DockerFixture.ago(9))
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addCache("c", size: "1GB", used: DockerFixture.ago(40))
    let content = try await docker.content()
    #expect(content.items.first { $0.tags == [pulled] }?.name == "tool")

    let executor = try docker.executor()
    let result = try await executor.removeFromDocker(content.items, context: content.context)
    #expect(result.lines.map(\.outcome) == Array(repeating: .done, count: 6))
    #expect(
        Set(try docker.removals()) == [
            "--context demo image rm --no-prune web:1", "--context demo image rm --no-prune web:latest",
            "--context demo image rm --no-prune sha256:\(id(2))", "--context demo image rm --no-prune \(pulled)",
            "--context demo container rm \(id(4))", "--context demo volume rm data",
            "--context demo builder prune --builder demo --force --filter until=720h",
        ]
    )
    #expect(try await docker.content().items.isEmpty)

    let operation = try await executor.history()[0]
    #expect(operation.kind == .delete && operation.status == .irreversible)
    #expect(operation.entries.first { $0.name == "web:1" }?.docker?.item.tags == ["web:1", "web:latest"])
    #expect(try await executor.restore(operation.entries).lines.isEmpty)
    #expect(HistoryTotals([operation]).freed == operation.entries.reduce(0) { $0 + $1.size })
    #expect(HistoryTotals([operation]).inTrash == 0)
}

@Test func `SAFE-004 FR-210 FR-211 what changed after the scan stays`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addImage(1, tags: ["app:dev"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addImage(2, tags: ["two:a"], size: "1GB", created: DockerFixture.ago(9))
    let used = try docker.demo.addImage(3, tags: ["used:1"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("again", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("needed", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addContainer(4, name: "ran", image: "sha256:x", finished: DockerFixture.ago(9))
    try docker.demo.addContainer(5, name: "up", image: "sha256:x", finished: DockerFixture.ago(9))
    let content = try await docker.content()

    // The tag moved to a new build.
    try docker.demo.addImage(1, tags: [], size: "1GB", created: DockerFixture.ago(9), digest: false)
    try docker.demo.addImage(6, tags: ["app:dev"], size: "1GB", created: DockerFixture.ago(0))
    try docker.demo.addImage(2, tags: ["two:a", "two:b"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("again", size: "1GB", created: DockerFixture.ago(0))
    try docker.demo.addContainer(4, name: "ran", image: "sha256:x", finished: DockerFixture.ago(1))
    try docker.demo.addContainer(5, name: "up", image: used, status: "running", volumes: ["needed"])

    let result = try await docker.executor().removeFromDocker(content.items, context: content.context)
    let outcomes = Dictionary(uniqueKeysWithValues: result.lines.map { ($0.subject.name, $0.outcome) })
    #expect(
        outcomes == [
            "app:dev": .skipped(.changed), "two:a": .skipped(.changed), "used:1": .skipped(.inUse),
            "again": .skipped(.changed), "needed": .skipped(.inUse), "ran": .skipped(.changed),
            "up": .skipped(.inUse),
        ]
    )
    #expect(try docker.removals().isEmpty)
}

@Test func `SAFE-011 Docker's refusal is shown and does not stop the rest`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addImage(1, tags: ["app:dev"], size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    FileManager.default.createFile(atPath: docker.demo.folder + "/refuse-image", contents: nil)
    let content = try await docker.content()
    let executor = try docker.executor()
    let result = try await executor.removeFromDocker(content.items, context: content.context)
    #expect(
        result.lines.map(\.outcome) == [
            .failed(.docker("Error response from daemon: conflict: image is in use")), .done,
        ]
    )
    #expect(try await executor.history()[0].problemCount == 1)
}

@Test func `FR-200 FR-201 nothing is removed when Docker is off or remote`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    let content = try await docker.content()
    let executor = try docker.executor()
    await #expect(throws: DockerUnavailable.self) {
        try await executor.removeFromDocker(content.items, context: "other")
    }
    try "tcp://10.0.0.1:2375".write(toFile: docker.demo.folder + "/endpoint", atomically: true, encoding: .utf8)
    await #expect(throws: DockerUnavailable.self) {
        try await executor.removeFromDocker(content.items, context: content.context)
    }
    try FileManager.default.removeItem(atPath: docker.demo.folder + "/endpoint")
    FileManager.default.createFile(atPath: docker.demo.folder + "/off", contents: nil)
    await #expect(throws: DockerUnavailable.self) {
        try await executor.removeFromDocker(content.items, context: content.context)
    }
    #expect(try docker.removals().isEmpty)
    #expect(try await executor.history().isEmpty)
}

@Test func `SAFE-014 a dry run removes nothing from Docker`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addCache("c", size: "1GB", used: DockerFixture.ago(40))
    let content = try await docker.content()
    let result = try await docker.executor(isDryRun: true)
        .removeFromDocker(content.items, context: content.context)
    #expect(result.lines.map(\.outcome) == [.shown, .shown])
    #expect(try docker.removals().isEmpty)
}

@Test func `SAFE-003 a crash during a removal from Docker is settled`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("there", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addVolume("gone", size: "1GB", created: DockerFixture.ago(9))
    let content = try await docker.content()
    try await docker.crash(content)
    try FileManager.default.removeItem(atPath: docker.demo.folder + "/volume/gone.json")
    let entries = try await docker.executor().history()[0].entries
    #expect(entries.first { $0.name == "gone" }?.state == .done)
    #expect(entries.first { $0.name == "there" }?.state == .skipped)
    #expect(entries.first { $0.name == "there" }?.problem == .interrupted)
}

@Test func `SAFE-003 without Docker nobody knows how a removal ended`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addImage(1, tags: ["app:dev"], size: "1GB", created: DockerFixture.ago(9))
    try await docker.crash(docker.content())
    let entries = try await docker.executor(hasDocker: false).history()[0].entries
    #expect(entries.map(\.state) == [.unknown, .unknown])
}

@Test func `SAFE-003 FR-211 another volume with the same name does not hide the loss`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    try docker.demo.addImage(1, tags: ["app:dev", "app:latest"], size: "1GB", created: DockerFixture.ago(9))
    try await docker.crash(docker.content())
    try docker.demo.addVolume("data", size: "0B", created: DockerFixture.ago(0))
    try docker.demo.addImage(1, tags: ["app:latest"], size: "1GB", created: DockerFixture.ago(9))
    let entries = try await docker.executor().history()[0].entries
    #expect(entries.first { $0.name == "data" }?.state == .done)
    #expect(entries.first { $0.name != "data" }?.state == .unknown)
}

@Test func `FR-210 tags that are gone are named when the next one is refused`() async throws {
    let docker = try DockerFixture()
    // Without digests, as in the older image store.
    try docker.demo.addImage(1, tags: ["web:1", "web:2"], size: "1GB", created: DockerFixture.ago(9), digest: false)
    try docker.set("refuse-name", "web:2")
    let content = try await docker.content()
    let result = try await docker.executor().removeFromDocker(content.items, context: content.context)
    let message = "Error response from daemon: conflict: web:2"
    #expect(result.lines.map(\.outcome) == [.failed(.tagsRemoved(["web:1"], message: message))])
}

@Test func `FR-210 an image is asked to go by every name it has`() {
    func references(_ tags: [String], _ digests: [String]) -> [String] {
        DockerItem(kind: .image, id: "sha256:1", tags: tags, digests: digests).references
    }
    #expect(references([], []) == ["sha256:1"])
    #expect(references(["app:a", "app:b"], []) == ["app:a", "app:b"])
    #expect(references(["app:a"], ["app@sha256:1", "mirror/app@sha256:1"]) == ["app:a", "mirror/app@sha256:1"])
    #expect(references([], ["a@sha256:1", "b@sha256:1"]) == ["a@sha256:1", "b@sha256:1"])
    #expect(references(["localhost:5000/app:a"], ["localhost:5000/app@sha256:1"]) == ["localhost:5000/app:a"])
}

@Test func `SAFE-011 a lost connection is not taken for a refusal`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    try docker.set("lose-volume")
    let content = try await docker.content()
    let result = try await docker.executor().removeFromDocker(content.items, context: content.context)
    #expect(result.lines.map(\.outcome) == [.done], "Docker says it is gone")
}

@Test func `SAFE-004 an unanswered question leaves everything in place`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addVolume("data", size: "1GB", created: DockerFixture.ago(9))
    let content = try await docker.content()
    try docker.set("broken-volume")
    let result = try await docker.executor().removeFromDocker(content.items, context: content.context)
    #expect(result.lines.map(\.outcome) == [.skipped(.docker("Internal server error"))])
    #expect(try docker.removals().isEmpty)
}

@Test func `FR-216 the size of the build cache is the one at the time of the action`() async throws {
    let docker = try DockerFixture()
    try docker.demo.addCache("a", size: "2GB", used: DockerFixture.ago(40))
    try docker.demo.addCache("b", size: "4GB", used: DockerFixture.ago(40))
    let content = try await docker.content()
    try FileManager.default.removeItem(atPath: docker.demo.folder + "/cache/b.df")
    let executor = try docker.executor()
    let first = try await executor.removeFromDocker(content.items, context: content.context)
    #expect(first.lines.map(\.outcome) == [.done])
    #expect(first.lines[0].subject.size == 2_000_000_000)
    #expect(try await HistoryTotals(executor.history()).freed == 2_000_000_000)
    let second = try await executor.removeFromDocker(content.items, context: content.context)
    #expect(second.lines.map(\.outcome) == [.skipped(.missing)])
}

@Test func `FR-003 layers shared by several images count once`() {
    let images = (1...8).map { DockerItem(kind: .image, id: "\($0)", size: 1_200, guaranteedSize: 100) }
    #expect(images.totalSize == 1_900)
    #expect([images[0]].totalSize == 1_200)
    #expect([DockerItem].init().totalSize == 0)
}

extension Executor {
    fileprivate func forgetResults() throws { try journal.execute("UPDATE entry SET state='intended'") }
}

@Test func `FR-201 after a crash only the local Docker is asked`() async throws {
    let docker = try DockerFixture()
    let volume = DockerItem(kind: .volume, id: "data", name: "data")
    do {
        let journal = try Journal(path: docker.fixture.database)
        let item = Item(
            kind: .dockerVolume,
            path: "data",
            size: 0,
            guaranteedSize: 0,
            identity: FileIdentity(volumeID: 0, fileID: 0, size: 0, modifiedAt: .distantPast),
            reason: .unusedInDocker
        )
        _ = try journal.addIntent(
            item,
            linkCount: 1,
            docker: DockerRecord(context: "server", item: volume),
            operation: try journal.addOperation(.delete, at: .now),
            volumeUUID: "",
            at: .now
        )
    }
    let entries = try await docker.executor().history().flatMap(\.entries)
    #expect(entries.map(\.state) == [.unknown])
    #expect(try !docker.demo.commands().contains { $0.contains("server") })
}

@Test func `SAFE-012 a digest like an option gets no command to copy`() {
    #expect(DockerItem(kind: .image, id: "a", digests: ["--all", "node@sha256:0"]).pullReferences == ["node@sha256:0"])
}
