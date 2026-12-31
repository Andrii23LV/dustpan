import Foundation

/// Something Docker keeps, exactly as it was when the user saw it. Not a file: it has no path and never goes to the Trash.
public struct DockerItem: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case image, container, volume, buildCache
    }

    public var kind: Kind
    /// Image and container ID, volume name.
    public var id: String
    /// Empty for an image without a tag and for the build cache.
    public var name: String
    public var size: Int64
    /// Space no other image shares.
    public var guaranteedSize: Int64
    public var createdAt: Date?
    /// Containers only.
    public var stoppedAt: Date?
    public var tags: [String]
    /// `postgres@sha256:…`
    public var digests: [String]
    /// The build history has this image. `false` proves nothing: the history is short (FR-215).
    public var isBuiltHere: Bool
    /// Docker made up the name of this volume (FR-205).
    public var isAnonymous: Bool
    /// "PostgreSQL": a guess from the name of the volume (FR-207).
    public var purpose: String?
    /// Where Docker keeps the volume, on the disk of its own virtual machine.
    public var mountPoint: String?
    /// A container that runs, an image or a volume that a container needs.
    public var isInUse: Bool

    public init(
        kind: Kind,
        id: String,
        name: String = "",
        size: Int64 = 0,
        guaranteedSize: Int64? = nil,
        createdAt: Date? = nil,
        stoppedAt: Date? = nil,
        tags: [String] = [],
        digests: [String] = [],
        isBuiltHere: Bool = false,
        isAnonymous: Bool = false,
        purpose: String? = nil,
        mountPoint: String? = nil,
        isInUse: Bool = false
    ) {
        self.kind = kind
        self.id = id
        self.name = name
        self.size = size
        self.guaranteedSize = guaranteedSize ?? size
        self.createdAt = createdAt
        self.stoppedAt = stoppedAt
        self.tags = tags
        self.digests = digests
        self.isBuiltHere = isBuiltHere
        self.isAnonymous = isAnonymous
        self.purpose = purpose
        self.mountPoint = mountPoint
        self.isInUse = isInUse
    }

    /// What `docker pull` needs to get exactly this image again. Empty when it cannot help (FR-214, FR-215).
    /// All of them: a name given on this Mac looks the same as the one from a registry.
    /// The commands are copied, and there a name must not become an option (SAFE-012).
    public var pullReferences: [String] {
        kind == .image && !isBuiltHere ? digests.filter { !$0.hasPrefix("-") } : []
    }

    /// Every name Docker knows the image by. Without them all gone the image stays (FR-210).
    public var references: [String] {
        guard kind == .image else { return [id] }
        // A digest goes together with the last tag of the same repository.
        let repositories = Set(tags.map(Self.repository))
        let all = tags + digests.filter { !repositories.contains(Self.repository($0)) }
        return all.isEmpty ? [id] : all
    }

    /// "localhost:5000/app" of "localhost:5000/app:dev" and "localhost:5000/app@sha256:…"
    private static func repository(_ reference: String) -> String {
        let name = reference.prefix { $0 != "@" }
        guard let colon = name.lastIndex(of: ":"), !name[colon...].contains("/") else { return String(name) }
        return String(name[..<colon])
    }
}

extension [DockerItem] {
    /// Layers that several images share count once (FR-003).
    public var totalSize: Int64 {
        reduce(0) { $0 + $1.guaranteedSize } + (map { $0.size - $0.guaranteedSize }.max() ?? 0)
    }
}

/// Everything in the local Docker at one moment.
public struct DockerContent: Hashable, Codable, Sendable {
    /// Goes into every command, so that nothing is ever removed from another Docker (FR-201).
    public var context: String
    public var items: [DockerItem]

    public init(context: String, items: [DockerItem]) {
        self.context = context
        self.items = items
    }

    /// One row of the table: things without a name of their own are shown together (FR-204, FR-217).
    public struct Row: Identifiable, Hashable, Sendable {
        public enum ID: Hashable, Sendable {
            case buildCache, untaggedImages, stoppedContainers, unnamedVolumes
            case item(String)
        }

        public var id: ID
        public var items: [DockerItem]
        public var size: Int64 { items.totalSize }
        public var guaranteedSize: Int64 { items.reduce(0) { $0 + $1.guaranteedSize } }
    }

    /// Images, containers and the cache. Largest first.
    public var rows: [Row] {
        rows { item in
            switch item.kind {
            case .image: item.name.isEmpty ? .untaggedImages : .item(item.id)
            case .container: .stoppedContainers
            case .buildCache: .buildCache
            case .volume: nil
            }
        }
    }

    /// Never in the same list as the rest: they may hold databases (FR-205).
    public var volumes: [Row] {
        rows { $0.kind == .volume ? $0.isAnonymous ? .unnamedVolumes : .item($0.id) : nil }
    }

    /// Takes space but cannot be removed now (FR-206).
    public var inUse: [DockerItem] { items.filter(\.isInUse) }

    private func rows(_ id: (DockerItem) -> Row.ID?) -> [Row] {
        var groups: [Row.ID: [DockerItem]] = [:]
        for item in items where !item.isInUse { if let id = id(item) { groups[id, default: []].append(item) } }
        return groups.map { id, items in Row(id: id, items: items.sorted { ($0.size, $1.id) > ($1.size, $0.id) }) }
            .sorted { ($0.size, $1.items[0].id) > ($1.size, $0.items[0].id) }
    }
}
