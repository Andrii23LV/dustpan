/// How much every folder takes. Lives only in memory: it is never saved, and it says nothing about what may go (SPC-*).
public struct SpaceMap: Sendable {
    public enum State: Hashable, Sendable {
        case counted
        /// The size is not known. Not the same as empty.
        case unreadable
        /// Private or excluded by the user: the app did not look inside.
        case protected
        /// Listing it would download it.
        case cloudOnly
        case otherVolume
    }

    public struct Folder: Identifiable, Sendable {
        /// The place in `folders`.
        public var id: Int
        public var parent: Int?
        /// The whole path for a folder the map starts with.
        public var name: String
        public var state = State.counted
        /// Everything inside, as it lies on the disk.
        public var size: Int64 = 0
        /// Only the files directly inside.
        public var filesSize: Int64 = 0
        /// Something inside was not counted, so the real size is larger.
        public var isIncomplete = false
        /// Largest first.
        public var children: [Int] = []

        public init(id: Int, parent: Int?, name: String) {
            self.id = id
            self.parent = parent
            self.name = name
        }
    }

    public private(set) var folders: [Folder] = []
    public private(set) var roots: [Int] = []

    public init() {}

    /// Parents come before what is inside them.
    public mutating func add(_ name: String, to parent: Int?) -> Int {
        let id = folders.count
        folders.append(Folder(id: id, parent: parent, name: name))
        return id
    }

    public mutating func setFilesSize(_ size: Int64, of id: Int) { folders[id].filesSize = size }
    public mutating func setState(_ state: State, of id: Int) { folders[id].state = state }

    /// Sums everything up. Call it once, when all folders are there.
    public mutating func finish() {
        for id in folders.indices.reversed() {
            folders[id].size += folders[id].filesSize
            if [.unreadable, .protected].contains(folders[id].state) { folders[id].isIncomplete = true }
            guard let parent = folders[id].parent else {
                roots.append(id)
                continue
            }
            folders[parent].size += folders[id].size
            folders[parent].children.append(id)
            if folders[id].isIncomplete { folders[parent].isIncomplete = true }
        }
        for id in folders.indices where folders[id].children.count > 1 {
            folders[id].children = sorted(folders[id].children)
        }
        roots = sorted(roots)
    }

    private func sorted(_ ids: [Int]) -> [Int] {
        ids.sorted { (folders[$0].size, folders[$1].name) > (folders[$1].size, folders[$0].name) }
    }

    public func path(of id: Int) -> String {
        var path = folders[id].name
        var next = folders[id].parent
        while let id = next {
            path = folders[id].name + "/" + path
            next = folders[id].parent
        }
        return path
    }
}
