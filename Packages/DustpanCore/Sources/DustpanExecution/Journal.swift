import DustpanModel
import Foundation
import SQLite3

/// The history cannot be written or read. Nothing may be changed until it works again (ERR-007).
public struct JournalError: Error, Hashable, Sendable {
    public let code: Int32
    public let message: String
}

/// Records what is about to happen before it happens. Not thread-safe: the executor owns it.
final class Journal {
    private let database: OpaquePointer
    private static let version: Int32 = 4

    init(path: String) throws {
        // SQLite would let everybody read a new file. Never opened when it exists: closing it would take away
        // the lock that another connection of this process holds.
        let file = open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if file >= 0 { close(file) }
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw JournalError(code: SQLITE_CANTOPEN, message: "The history is a link")
        }
        for name in [path, path + "-wal"] { OwnFiles.restrict(name) }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_EXRESCODE
        let code = sqlite3_open_v2(path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let error = JournalError(code: code, message: String(cString: sqlite3_errstr(code)))
            sqlite3_close_v2(handle)
            throw error
        }
        database = handle
        // A write in `prepare` fails when the file is read-only or damaged, so problems show up before any action.
        try prepare()
        // What an older version left, or what did not work the last time. On a full disk it waits for the next launch.
        try? dropTraces()
    }

    deinit { sqlite3_close_v2(database) }

    private func prepare() throws {
        // The exclusive lock keeps a second copy of the app from working with the same history.
        for pragma in [
            "locking_mode=EXCLUSIVE", "journal_mode=WAL", "synchronous=FULL", "fullfsync=1", "checkpoint_fullfsync=1",
            "foreign_keys=ON",
            // By default some of what was removed stays in free pages.
            "secure_delete=ON",
        ] { try execute("PRAGMA \(pragma)") }
        guard try rows("PRAGMA quick_check(1)", read: { $0.text(0) }) == ["ok"] else {
            throw JournalError(code: SQLITE_CORRUPT, message: "quick_check failed")
        }
        let version = try rows("PRAGMA user_version") { Int32($0.int(0)) }.first ?? 0
        guard version <= Self.version else {
            throw JournalError(code: SQLITE_SCHEMA, message: "The history was written by a newer version")
        }
        try transaction {
            if version < 1 {
                try execute(
                    """
                    CREATE TABLE operation(
                        id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, undo_of INTEGER,
                        started_at REAL NOT NULL);
                    CREATE TABLE entry(
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        operation_id INTEGER NOT NULL REFERENCES operation(id) ON DELETE CASCADE,
                        undo_of INTEGER, item_kind TEXT NOT NULL, source_path TEXT NOT NULL, result_path TEXT,
                        volume_uuid TEXT NOT NULL, file_id INTEGER NOT NULL, size INTEGER NOT NULL,
                        guaranteed_size INTEGER NOT NULL, reason TEXT NOT NULL, state TEXT NOT NULL, problem TEXT,
                        updated_at REAL NOT NULL);
                    CREATE INDEX entry_operation ON entry(operation_id);
                    """
                )
            }
            if version < 2 { try execute("ALTER TABLE entry ADD COLUMN link_count INTEGER NOT NULL DEFAULT 1") }
            if version < 3 { try execute("ALTER TABLE entry ADD COLUMN worktree TEXT") }
            if version < 4 { try execute("ALTER TABLE entry ADD COLUMN docker TEXT") }
            try execute("PRAGMA user_version=\(Self.version)")
        }
    }

    // MARK: Writing

    func addOperation(_ kind: HistoryOperation.Kind, undoOf: Int64? = nil, at date: Date) throws -> Int64 {
        try run(
            "INSERT INTO operation(kind, undo_of, started_at) VALUES(?,?,?)",
            kind.rawValue,
            undoOf,
            date.timeIntervalSince1970
        )
        return sqlite3_last_insert_rowid(database)
    }

    func addIntent(
        _ item: Item,
        linkCount: Int,
        worktree: WorktreeRecord? = nil,
        docker: DockerRecord? = nil,
        resultPath: String? = nil,
        operation: Int64,
        volumeUUID: String,
        at date: Date
    ) throws -> Int64 {
        try run(
            """
            INSERT INTO entry(operation_id, worktree, docker, link_count, item_kind, source_path, volume_uuid, file_id,
                size, guaranteed_size, reason, state, updated_at, result_path) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            operation,
            try worktree.map(JSONText.encode),
            try docker.map(JSONText.encode),
            Int64(linkCount),
            item.kind.rawValue,
            item.path,
            volumeUUID,
            Int64(bitPattern: item.identity.fileID),
            item.size,
            item.guaranteedSize,
            try JSONText.encode(item.reason),
            EntryState.intended.rawValue,
            date.timeIntervalSince1970,
            resultPath
        )
        return sqlite3_last_insert_rowid(database)
    }

    /// - Parameter fileID: of the object at `source` now; a sorted document may have been saved as a new file.
    func addRestoreIntent(
        _ entry: HistoryEntry,
        from source: String,
        to destination: String,
        fileID: UInt64? = nil,
        operation: Int64,
        at date: Date
    ) throws -> Int64 {
        try run(
            """
            INSERT INTO entry(operation_id, undo_of, worktree, link_count, item_kind, source_path, result_path,
                volume_uuid, file_id, size, guaranteed_size, reason, state, updated_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            operation,
            entry.id,
            try entry.worktree.map(JSONText.encode),
            Int64(entry.linkCount),
            entry.kind.rawValue,
            source,
            destination,
            entry.volumeUUID,
            Int64(bitPattern: fileID ?? entry.fileID),
            entry.size,
            entry.guaranteedSize,
            try JSONText.encode(entry.reason),
            EntryState.intended.rawValue,
            date.timeIntervalSince1970
        )
        return sqlite3_last_insert_rowid(database)
    }

    /// - Parameters:
    ///   - resultPath: `nil` keeps the path that is already recorded.
    ///   - fileID: set when another object than intended was moved.
    ///   - problem: `nil` keeps the one that is already recorded, so that a failure is never forgotten.
    func update(
        _ entry: Int64,
        state: EntryState,
        resultPath: String? = nil,
        fileID: UInt64? = nil,
        problem: Problem? = nil,
        at date: Date
    ) throws {
        try run(
            """
            UPDATE entry SET state=?, result_path=coalesce(?, result_path), file_id=coalesce(?, file_id),
                problem=coalesce(?, problem), updated_at=? WHERE id=?
            """,
            state.rawValue,
            resultPath,
            fileID.map(Int64.init(bitPattern:)),
            try problem.map(JSONText.encode),
            date.timeIntervalSince1970,
            entry
        )
    }

    /// Both rows change together, so a crash cannot leave an object that is back but still looks restorable.
    func finishRestore(_ entry: Int64, original: Int64, path: String, at date: Date) throws {
        try transaction {
            try update(entry, state: .done, resultPath: path, at: date)
            try update(original, state: .restored, at: date)
        }
    }

    func removeOperations(before date: Date) throws {
        try run("DELETE FROM operation WHERE started_at < ?", date.timeIntervalSince1970)
    }

    /// What was removed is still in the log next to the file until this is done.
    func dropTraces() throws {
        if let free = try rows("PRAGMA freelist_count", read: { $0.int(0) }).first, free > 0 {
            try execute("PRAGMA temp_store=MEMORY")
            try execute("VACUUM")
        }
        try execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Reading

    /// Newest first.
    func operations() throws -> [HistoryOperation] {
        let entries = try rows(
            """
            SELECT id, operation_id, undo_of, item_kind, source_path, result_path, volume_uuid, file_id, size,
                guaranteed_size, reason, state, problem, updated_at, link_count, worktree, docker FROM entry ORDER BY id
            """
        ) { row in
            guard let kind = ItemKind(rawValue: row.text(3)), let state = EntryState(rawValue: row.text(11)) else {
                throw JournalError(code: SQLITE_CORRUPT, message: "Unknown value in entry \(row.int(0))")
            }
            return HistoryEntry(
                id: row.int(0),
                operationID: row.int(1),
                undoOf: row.optionalInt(2),
                kind: kind,
                sourcePath: row.text(4),
                resultPath: row.optionalText(5),
                volumeUUID: row.text(6),
                fileID: UInt64(bitPattern: row.int(7)),
                size: row.int(8),
                guaranteedSize: row.int(9),
                reason: try row.json(10, Reason.self),
                state: state,
                problem: row.optionalText(12) == nil ? nil : try row.json(12, Problem.self),
                updatedAt: Date(timeIntervalSince1970: row.double(13)),
                linkCount: Int(row.int(14)),
                worktree: row.optionalText(15) == nil ? nil : try row.json(15, WorktreeRecord.self),
                docker: row.optionalText(16) == nil ? nil : try row.json(16, DockerRecord.self)
            )
        }
        let byOperation = Dictionary(grouping: entries, by: \.operationID)
        return try rows("SELECT id, kind, undo_of, started_at FROM operation ORDER BY id DESC") { row in
            guard let kind = HistoryOperation.Kind(rawValue: row.text(1)) else {
                throw JournalError(code: SQLITE_CORRUPT, message: "Unknown value in operation \(row.int(0))")
            }
            return HistoryOperation(
                id: row.int(0),
                kind: kind,
                undoOf: row.optionalInt(2),
                startedAt: Date(timeIntervalSince1970: row.double(3)),
                entries: byOperation[row.int(0)] ?? []
            )
        }.filter { !$0.entries.isEmpty }
    }

    // MARK: SQLite

    private struct Row {
        let statement: OpaquePointer
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func optionalInt(_ column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column)
        }
        func optionalText(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        func text(_ column: Int32) -> String { optionalText(column) ?? "" }
        func json<T: Decodable>(_ column: Int32, _ type: T.Type) throws -> T {
            do {
                return try JSONDecoder().decode(type, from: Data(text(column).utf8))
            } catch {
                throw JournalError(code: SQLITE_CORRUPT, message: "Unreadable value in column \(column)")
            }
        }
    }

    func execute(_ sql: String) throws { try check(sqlite3_exec(database, sql, nil, nil, nil)) }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: Any?...) throws {
        _ = try rows(sql, values) { _ in }
    }

    private func rows<T>(_ sql: String, _ values: [Any?] = [], read: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(database, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        guard let statement else { throw JournalError(code: SQLITE_MISUSE, message: "Empty statement") }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let index = Int32(index + 1)
            switch value {
            case let value as String: try check(sqlite3_bind_text(statement, index, value, -1, copy))
            case let value as Int64: try check(sqlite3_bind_int64(statement, index, value))
            case let value as Double: try check(sqlite3_bind_double(statement, index, value))
            default: try check(sqlite3_bind_null(statement, index))
            }
        }
        var result: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { throw lastError(code) }
            result.append(try read(Row(statement: statement)))
        }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw lastError(code) }
    }

    private func lastError(_ code: Int32) -> JournalError {
        JournalError(code: code, message: String(cString: sqlite3_errmsg(database)))
    }
}
