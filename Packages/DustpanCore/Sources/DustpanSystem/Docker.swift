import DustpanModel
import Foundation

/// Questions to Docker. Nothing here changes anything: the commands that do live in DustpanExecution.
package struct Docker: Sendable {
    private struct Context: Decodable {
        var name: String
        var current: Bool
        var dockerEndpoint: String
    }

    package var command: Command

    package static let installed: Docker? = [
        "/usr/local/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker",
    ].first { access($0, X_OK) == 0 }.map { Docker(executable: $0) }

    package init(executable: String) { command = Command(executable) }

    /// "Stop" waits for the current action instead of cutting it off (FR-701).
    package var uncancellable: Docker {
        var docker = self
        docker.command.isCancellable = false
        return docker
    }

    /// Never starts Docker.
    /// - Parameter host: `DOCKER_HOST` of the app. It overrides the context for the user's own commands,
    ///   so another computer there means that the user works with that one.
    package func state(host: String? = ProcessInfo.processInfo.environment["DOCKER_HOST"]) -> DockerState {
        if let host, !host.isEmpty, !Self.isLocal(host) { return .remote(name: host) }
        do {
            let list = try command.run(["context", "ls", "--format", "{{json .}}"]).output
            let contexts = try list.split(separator: UInt8(ascii: "\n")).map {
                try Self.decoder.decode(Context.self, from: $0)
            }
            guard let current = contexts.first(where: \.current) else { return .unavailable("No current context") }
            guard Self.isLocal(current.dockerEndpoint) else { return .remote(name: current.name) }
            do {
                _ = try command.run(["--context", current.name, "version", "--format", "{{json .Server}}"])
                return .ready(context: current.name)
            } catch let failure as Command.Failure where failure.message.contains("Cannot connect to the Docker daemon")
            {
                return .notRunning
            }
        } catch let failure as Command.Failure {
            return .unavailable(failure.message.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    // MARK: Content

    /// Records of the build cache that nobody has used for this long may go (FR-212).
    package static let cacheAge = 30

    private struct Usage: Decodable {
        struct Image: Decodable { var id, size, uniqueSize: String }
        struct Container: Decodable { var id, size: String }
        struct Volume: Decodable { var name, size: String }
        struct Cache: Decodable { var cacheType, inUse, lastUsedAt, shared, size: String }
        var images: [Image]?
        var containers: [Container]?
        var volumes: [Volume]?
        var buildCache: [Cache]?

        /// Exactly what "builder prune" without "--all" takes: shared layers and internal records stay.
        func oldCacheSize(now: Date) -> Int64 {
            let old = (buildCache ?? []).filter { record in
                guard record.inUse == "false", record.shared == "false",
                    !["internal", "frontend"].contains(record.cacheType),
                    let days = Age.days(since: Docker.date(record.lastUsedAt), now: now)
                else { return false }
                return days >= Docker.cacheAge
            }
            return old.reduce(0) { $0 + Docker.bytes($1.size) }
        }
    }

    private func usage(_ context: String) throws -> Usage {
        let data = try ask(context, ["system", "df", "-v", "--format", "{{json .}}"], timeout: 180)
        return try Self.decoder.decode(Usage.self, from: data)
    }

    /// How much of the build cache may go now.
    package func oldCacheSize(_ context: String) throws -> Int64 { try usage(context).oldCacheSize(now: .now) }

    package func content(context: String, now: Date = .now) throws -> DockerContent {
        let usage = try usage(context)
        let containers = try containers(context)
        let imagesInUse = Set(containers.map(\.imageID))
        let volumesInUse = Set(containers.flatMap(\.volumes))
        let built = (try? builtDigests(context)) ?? []
        var items: [DockerItem] = []

        let sizes = Dictionary((usage.images ?? []).map { ($0.id, $0) }) { first, _ in first }
        for image in try images(context, ids: Array(sizes.keys)) {
            let size = sizes[image.id]
            items.append(
                DockerItem(
                    kind: .image,
                    id: image.id,
                    name: image.name,
                    size: Self.bytes(size?.size),
                    guaranteedSize: min(Self.bytes(size?.size), Self.bytes(size?.uniqueSize)),
                    createdAt: image.createdAt,
                    tags: image.tags,
                    digests: image.digests,
                    isBuiltHere: built.contains(image.id) || image.digests.contains { built.contains($0.digest) },
                    isInUse: imagesInUse.contains(image.id)
                )
            )
        }
        let containerSizes = Dictionary((usage.containers ?? []).map { ($0.id, $0.size) }) { first, _ in first }
        for container in containers {
            let size = containerSizes.first { container.id.hasPrefix($0.key) }?.value
            items.append(
                DockerItem(
                    kind: .container,
                    id: container.id,
                    name: container.name,
                    size: Self.bytes(size),
                    createdAt: container.createdAt,
                    stoppedAt: container.stoppedAt,
                    isInUse: !container.isStopped
                )
            )
        }
        let volumeSizes = Dictionary((usage.volumes ?? []).map { ($0.name, $0.size) }) { first, _ in first }
        for volume in try volumes(context, names: Array(volumeSizes.keys)) {
            items.append(
                DockerItem(
                    kind: .volume,
                    id: volume.name,
                    name: volume.name,
                    size: Self.bytes(volumeSizes[volume.name]),
                    createdAt: volume.createdAt,
                    isAnonymous: volume.labels["com.docker.volume.anonymous"] != nil,
                    purpose: Self.purpose(of: volume),
                    mountPoint: volume.mountPoint,
                    isInUse: volumesInUse.contains(volume.name)
                )
            )
        }
        let cacheSize = usage.oldCacheSize(now: now)
        if cacheSize > 0 { items.append(DockerItem(kind: .buildCache, id: "build-cache", size: cacheSize)) }
        return DockerContent(context: context, items: items)
    }

    package struct Container: Sendable {
        package var id: String
        package var name: String
        package var imageID: String
        /// Never running, paused or restarting.
        package var isStopped: Bool
        package var createdAt: Date?
        package var stoppedAt: Date?
        package var volumes: [String]
    }

    /// All of them, stopped ones too (FR-202).
    package func containers(_ context: String) throws -> [Container] {
        struct Record: Decodable {
            struct State: Decodable { var status, finishedAt: String }
            struct Mount: Decodable {
                var type: String
                var name: String?
            }
            var id, name, image, created: String
            var state: State
            var mounts: [Mount]
        }
        let ids = try lines(ask(context, ["container", "ls", "--all", "--quiet", "--no-trunc"]))
        return try inspect(context, "container", ids).map { (record: Record) in
            Container(
                id: record.id,
                name: String(record.name.drop { $0 == "/" }),
                imageID: record.image,
                isStopped: ["exited", "created", "dead"].contains(record.state.status),
                createdAt: Self.date(record.created),
                stoppedAt: Self.date(record.state.finishedAt),
                volumes: record.mounts.filter { $0.type == "volume" }.compactMap(\.name)
            )
        }
    }

    package struct Image: Sendable {
        package var id: String
        package var tags: [String]
        package var digests: [String]
        package var createdAt: Date?
        /// Without a tag the repository is still known when the image was pulled by digest.
        package var name: String { String((tags.first ?? digests.first ?? "").prefix { $0 != "@" }) }
    }

    /// - Parameter ids: IDs, or tags to see what they point at now.
    package func images(_ context: String, ids: [String]) throws -> [Image] {
        struct Record: Decodable {
            var id: String
            var repoTags, repoDigests: [String]?
            var created: String?
        }
        return try inspect(context, "image", ids).map { (record: Record) in
            Image(
                id: record.id,
                // An image pulled by digest has "name@sha256:…" here.
                tags: (record.repoTags ?? []).filter { !$0.hasSuffix(":<none>") }.sorted(),
                digests: (record.repoDigests ?? []).filter { !$0.hasPrefix("<none>") }.sorted(),
                createdAt: record.created.flatMap(Self.date)
            )
        }
    }

    package struct Volume: Sendable {
        package var name: String
        package var createdAt: Date?
        package var mountPoint: String?
        package var labels: [String: String]
    }

    package func volumes(_ context: String, names: [String]) throws -> [Volume] {
        struct Record: Decodable {
            var name: String
            var createdAt, mountpoint: String?
            var labels: [String: String]?
        }
        return try inspect(context, "volume", names).map { (record: Record) in
            Volume(
                name: record.name,
                createdAt: record.createdAt.flatMap(Self.date),
                mountPoint: record.mountpoint,
                labels: record.labels ?? [:]
            )
        }
    }

    /// Digests of the images made on this Mac, as far as the build history goes back (decision 0011).
    private func builtDigests(_ context: String) throws -> Set<String> {
        struct Record: Decodable {
            struct Attachment: Decodable { var digest: String? }
            var attachments: [Attachment]?
        }
        // The builder has the name of the context. Another one may be on another computer.
        let builder = ["buildx", "history"]
        let records = try lines(ask(context, builder + ["ls", "--builder", context, "--format", "{{.Ref}}"]))
            .map { $0.split(separator: "/").last.map(String.init) ?? $0 }.filter { !$0.hasPrefix("-") }
        let found = Results<String>()
        DispatchQueue.concurrentPerform(iterations: min(6, records.count)) { worker in
            for index in stride(from: worker, to: records.count, by: 6) {
                let arguments = builder + ["inspect", "--builder", context, "--format", "json", records[index]]
                guard let data = try? ask(context, arguments),
                    let record = try? Self.decoder.decode(Record.self, from: data)
                else { continue }
                found.add((record.attachments ?? []).compactMap(\.digest))
            }
        }
        return Set(found.all)
    }

    private final class Results<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Value] = []
        func add(_ new: [Value]) { lock.withLock { values += new } }
        var all: [Value] { lock.withLock { values } }
    }

    // MARK: Commands

    package func ask(_ context: String, _ arguments: [String], timeout: TimeInterval = 60) throws -> Data {
        try command.run(["--context", context] + arguments, timeout: timeout).output
    }

    /// A name that would be taken for an option never reaches Docker. It gives no such names itself.
    package static func checked(_ names: [String]) throws -> [String] {
        if let name = names.first(where: { $0.isEmpty || $0.hasPrefix("-") }) {
            throw Command.Failure(status: 0, message: "Unexpected name “\(name)”")
        }
        return names
    }

    private func lines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Something may disappear between the list and this question. Then Docker still answers about the rest.
    private func inspect<Record: Decodable>(_ context: String, _ kind: String, _ ids: [String]) throws -> [Record] {
        guard !ids.isEmpty else { return [] }
        let arguments = ["--context", context, kind, "inspect", "--format", "{{json .}}"] + (try Self.checked(ids))
        let answer = try command.run(arguments, timeout: 60, accepting: [0, 1])
        let records = lines(answer.output)
        guard answer.status == 0 || !records.isEmpty else { return try missing(context) }
        return try records.map { try Self.decoder.decode(Record.self, from: Data($0.utf8)) }
    }

    /// Nothing found is an answer only while Docker itself works.
    private func missing<Record>(_ context: String) throws -> [Record] {
        _ = try ask(context, ["version", "--format", "{{json .Server}}"])
        return []
    }

    // MARK: Values

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Docker writes "ID", "Id" and "RepoTags"; here they are `id` and `repoTags`.
    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let name = path[path.count - 1].stringValue
            return Key(stringValue: name == "ID" ? "id" : name.prefix(1).lowercased() + name.dropFirst())
        }
        return decoder
    }

    /// "2.114GB", "20.5kB (virtual 45MB)", "N/A"
    static func bytes(_ text: String?) -> Int64 {
        guard let text else { return 0 }
        let number = text.prefix { $0.isNumber || $0 == "." }
        let unit = text.dropFirst(number.count).prefix { $0.isLetter }
        let factors: [String: Double] = ["B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
        guard let value = Double(number), let factor = factors[String(unit)] else { return 0 }
        return Int64(exactly: (value * factor).rounded()) ?? 0
    }

    /// Three formats: "2026-12-17T11:54:16.123Z", "…+02:00" and "2026-12-16 22:05:12.055 +0000 UTC".
    /// Docker writes the year 1 when there is no date.
    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: " ")
        var text = parts.count >= 3 ? "\(parts[0])T\(parts[1])\(parts[2])" : text
        // Nanoseconds are too long for the parser, and nobody needs them.
        if let point = text.firstIndex(of: ".") {
            text.removeSubrange(point..<(text[point...].dropFirst().firstIndex { !$0.isNumber } ?? text.endIndex))
        }
        guard let date = try? Date(text, strategy: .iso8601), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    private static func purpose(of volume: Volume) -> String? {
        let names = [volume.name, volume.labels["com.docker.compose.volume"] ?? ""].map { $0.lowercased() }
        let known = [
            ("postgres", "PostgreSQL"), ("pgdata", "PostgreSQL"), ("pg_data", "PostgreSQL"), ("mysql", "MySQL"),
            ("mariadb", "MariaDB"), ("mongo", "MongoDB"), ("redis", "Redis"), ("elastic", "Elasticsearch"),
            ("clickhouse", "ClickHouse"), ("rabbit", "RabbitMQ"), ("kafka", "Kafka"), ("minio", "MinIO"),
        ]
        return known.first { key, _ in names.contains { $0.contains(key) } }?.1
    }

    private static func isLocal(_ address: String) -> Bool { address.hasPrefix("unix://") }
}

extension String {
    /// `sha256:…` of `postgres@sha256:…`
    fileprivate var digest: String { split(separator: "@").last.map(String.init) ?? self }
}
