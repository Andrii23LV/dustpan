import DustpanModel
import DustpanSystem
import Foundation

public enum EntryState: String, Codable, CaseIterable, Sendable {
    /// Written before the action. Still there after a restart means the app stopped halfway.
    case intended
    case done
    /// Dry run: nothing was changed.
    case shown
    case skipped
    case failed
    case unknown
    case restored
    /// No longer in the Trash.
    case gone
}

public struct WorktreeRecord: Hashable, Codable, Sendable {
    /// The main worktree, or the folder of a bare repository.
    public var repository: String
    /// `nil` for a detached HEAD.
    public var branch: String?
    public var commit: String
}

public struct DockerRecord: Hashable, Codable, Sendable {
    public var context: String
    /// With the tags and digests that help to get an image back (FR-214).
    public var item: DockerItem
}

public struct HistoryEntry: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let operationID: Int64
    /// The entry this one puts back.
    let undoOf: Int64?
    public let kind: ItemKind
    public let sourcePath: String
    /// Where the object went: into the Trash, or back to its place.
    public let resultPath: String?
    let volumeUUID: String
    let fileID: UInt64
    public let size: Int64
    public let guaranteedSize: Int64
    public let reason: Reason
    public let state: EntryState
    public let problem: Problem?
    public let updatedAt: Date
    /// More than one when the file had other names, which share its file ID.
    let linkCount: Int
    /// What is needed to make a removed worktree again.
    public let worktree: WorktreeRecord?
    public let docker: DockerRecord?

    /// The user's own path, never the one inside the Trash.
    public var originalPath: String { undoOf == nil ? sourcePath : resultPath ?? sourcePath }
    public var name: String {
        docker == nil ? (originalPath as NSString).lastPathComponent : originalPath
    }

    /// Where it is in the Trash, `nil` when it never got there or has left it (PRV-041).
    public var trashPath: String? {
        guard state == .done, undoOf == nil, docker == nil, kind != .worktree else { return nil }
        if case .sorted = reason { return nil }
        return resultPath
    }

    /// The object as it is in the Trash now, for a look at it (PRV-040).
    public var trashed: Item? {
        guard let trashPath else { return nil }
        let current = try? FileStatus(path: trashPath).identity
        // Something else may have its name by now. An identity that fits nothing makes the preview refuse it.
        let unknown = FileIdentity(volumeID: 0, fileID: fileID, size: size, modifiedAt: .distantPast)
        return Item(
            kind: kind,
            path: trashPath,
            size: size,
            guaranteedSize: guaranteedSize,
            identity: current?.fileID == fileID ? current ?? unknown : unknown,
            reason: reason
        )
    }
}

public struct HistoryOperation: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case trash, restore
        /// Files moved into folders.
        case sort
        /// Docker has no Trash.
        case delete

        var isReversible: Bool { self == .trash || self == .sort }
    }

    /// Exactly one per operation (FR-511).
    public enum Status: Hashable, Sendable {
        case canRestore(Int)
        case restored(Int, of: Int)
        case gone
        /// Nothing was changed: a dry run, or every item was skipped or failed.
        case nothingDone
        /// The app stopped halfway and cannot tell what happened.
        case unknown
        case irreversible
    }

    public let id: Int64
    public let kind: Kind
    public let undoOf: Int64?
    public let startedAt: Date
    public let entries: [HistoryEntry]

    public var status: Status {
        func count(_ state: EntryState) -> Int { entries.count { $0.state == state } }
        if kind == .restore { return .irreversible }
        if count(.done) > 0 { return kind == .delete ? .irreversible : .canRestore(count(.done)) }
        if count(.restored) > 0 { return .restored(count(.restored), of: count(.restored) + count(.gone)) }
        if count(.gone) > 0 { return .gone }
        return count(.unknown) > 0 ? .unknown : .nothingDone
    }

    /// Items the operation did not manage, so that a failure is never hidden behind the rest.
    public var problemCount: Int {
        entries.count { [.skipped, .failed, .unknown].contains($0.state) || $0.problem != nil }
    }

    /// What the operation really did, without skipped and failed items.
    public var changed: [HistoryEntry] {
        entries.filter { [.done, .restored, .gone].contains($0.state) }
    }
}

public struct HistoryTotals: Hashable, Sendable {
    /// Left the Trash for good.
    public var freed: Int64 = 0
    public var inTrash: Int64 = 0

    /// - Parameter since: when it had to leave the Trash, or to be deleted, to count as freed.
    public init(_ operations: [HistoryOperation], since: Date = .distantPast) {
        let entries = operations.filter { $0.kind == .trash || $0.kind == .delete }.flatMap(\.entries)
        for entry in entries {
            // Git and Docker delete at once; only the ignored files of a worktree go to the Trash.
            let isDeleted = (entry.kind == .worktree || entry.docker != nil) && entry.state == .done
            if entry.state == .gone || isDeleted, entry.updatedAt >= since {
                freed += entry.kind == .worktree ? Self.freedSize(of: entry, among: entries) : entry.guaranteedSize
            }
            if entry.state == .done, !isDeleted { inTrash += entry.size }
        }
    }

    /// The scan measured the worktree with everything inside. What went to the Trash from there is an entry of its own.
    private static func freedSize(of worktree: HistoryEntry, among entries: [HistoryEntry]) -> Int64 {
        // Nobody knows how much git left behind.
        guard worktree.problem != .leftovers else { return 0 }
        // A folder may have been cleaned more than once. The size had only the last one in it.
        var inside: [String: HistoryEntry] = [:]
        for entry in entries where entry.sourcePath.hasPrefix(worktree.sourcePath + "/") {
            let wentWithIt = entry.operationID == worktree.operationID && entry.reason == .ignoredInWorktree
            guard wentWithIt || entry.id < worktree.id, entry.id > inside[entry.sourcePath]?.id ?? 0 else { continue }
            inside[entry.sourcePath] = entry
        }
        let apart = inside.values.filter { entry in
            switch entry.state {
            case .done, .gone, .unknown: true
            // Put back before, it was in the worktree again.
            case .restored: entry.updatedAt > worktree.updatedAt
            default: false
            }
        }
        return max(0, worktree.guaranteedSize - apart.reduce(0) { $0 + $1.guaranteedSize })
    }
}

extension [HistoryOperation] {
    private struct Row: Encodable {
        var operation: Int64
        var date: Date
        var action: HistoryOperation.Kind
        var kind: ItemKind
        var path: String
        var resultPath: String?
        var size: Int64
        var state: EntryState
        var reason: Reason
        var problem: Problem?
    }

    private var rows: [Row] {
        flatMap { operation in
            operation.entries.map {
                Row(
                    operation: operation.id,
                    date: operation.startedAt,
                    action: operation.kind,
                    kind: $0.kind,
                    path: $0.sourcePath,
                    resultPath: $0.resultPath,
                    size: $0.size,
                    state: $0.state,
                    reason: $0.reason,
                    problem: $0.problem
                )
            }
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    public func csv() throws -> Data {
        func quoted(_ text: String) -> String {
            // Excel and Numbers would run a cell that starts like a formula.
            let isFormula = text.unicodeScalars.first.map("=+-@\t\r".unicodeScalars.contains) ?? false
            return "\"" + (isFormula ? "'" : "") + text.replacing("\"", with: "\"\"") + "\""
        }
        let lines = try rows.map { row in
            [
                String(row.operation), row.date.formatted(.iso8601), row.action.rawValue, row.kind.rawValue,
                quoted(row.path), quoted(row.resultPath ?? ""), String(row.size), row.state.rawValue,
                quoted(try JSONText.encode(row.reason)), quoted(try row.problem.map(JSONText.encode) ?? ""),
            ].joined(separator: ",")
        }
        let header = "operation,date,action,kind,path,resultPath,size,state,reason,problem"
        return Data(([header] + lines).joined(separator: "\r\n").utf8)
    }
}

enum JSONText {
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
