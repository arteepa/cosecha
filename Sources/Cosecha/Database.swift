import Foundation
import SQLite3

enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null

    static func optional(_ value: Int64?) -> SQLValue { value.map { .int($0) } ?? .null }
    static func optional(_ value: Double?) -> SQLValue { value.map { .double($0) } ?? .null }
}

struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal SQLite wrapper. Plain SQLite keeps the data easy to inspect and reuse
/// from later milestones (reports, CLI, exports) without the app running.
final class Database {
    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError(message: "Could not open database at \(path): \(message)")
        }
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" { try execute("PRAGMA journal_mode = WAL") }
        try Schema.migrate(self)
    }

    deinit { sqlite3_close(handle) }

    private var lastErrorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError(message: lastErrorMessage)
        }
    }

    @discardableResult
    func run(_ sql: String, _ params: [SQLValue] = []) throws -> Int64 {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError(message: lastErrorMessage)
        }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Rows changed by the most recent INSERT/UPDATE/DELETE.
    var changes: Int { Int(sqlite3_changes(handle)) }

    func query<T>(_ sql: String, _ params: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var results: [T] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW, let statement else { throw DatabaseError(message: lastErrorMessage) }
            results.append(map(Row(statement: statement)))
        }
        return results
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(message: lastErrorMessage)
        }
        for (offset, param) in params.enumerated() {
            let index = Int32(offset + 1)
            switch param {
            case .int(let value): sqlite3_bind_int64(statement, index, value)
            case .double(let value): sqlite3_bind_double(statement, index, value)
            case .text(let value): sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }
}

struct Row {
    let statement: OpaquePointer

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func bool(_ column: Int32) -> Bool { int(column) != 0 }
    func string(_ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func optionalInt(_ column: Int32) -> Int64? { isNull(column) ? nil : int(column) }
    func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
    func optionalString(_ column: Int32) -> String? { isNull(column) ? nil : string(column) }
}

enum Schema {
    /// Append-only list of migrations; index + 1 is the resulting `user_version`.
    static let migrations: [String] = [
        """
        CREATE TABLE clients (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE projects (
            id INTEGER PRIMARY KEY,
            client_id INTEGER REFERENCES clients(id) ON DELETE SET NULL,
            name TEXT NOT NULL,
            color TEXT NOT NULL DEFAULT '#E8743B',
            archived INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE TABLE tasks (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE time_entries (
            id INTEGER PRIMARY KEY,
            project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE RESTRICT,
            task_id INTEGER REFERENCES tasks(id) ON DELETE SET NULL,
            notes TEXT NOT NULL DEFAULT '',
            spent_date TEXT NOT NULL,          -- local calendar day, YYYY-MM-DD
            seconds REAL NOT NULL DEFAULT 0,   -- accumulated time, excluding the running span
            timer_started_at REAL,             -- unix time; non-NULL while the timer runs
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX time_entries_spent_date ON time_entries(spent_date);
        CREATE INDEX time_entries_running ON time_entries(timer_started_at) WHERE timer_started_at IS NOT NULL;
        """,
        // Heartbeat of the running timer (unix time), refreshed while Cosecha runs. Lets a
        // timer left running by a crash be stopped at the last moment it was really tracked.
        "ALTER TABLE time_entries ADD COLUMN timer_alive_at REAL;",
        // Milestone 3: wall-clock start/end of entries, and favorites.
        """
        ALTER TABLE time_entries ADD COLUMN started_at REAL;
        ALTER TABLE time_entries ADD COLUMN ended_at REAL;
        UPDATE time_entries SET started_at = timer_started_at WHERE timer_started_at IS NOT NULL AND seconds = 0;
        CREATE TABLE favorites (
            id INTEGER PRIMARY KEY,
            project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
            task_id INTEGER REFERENCES tasks(id) ON DELETE CASCADE,
            sort_order INTEGER NOT NULL DEFAULT 0
        );
        """,
        // Milestone 4: billable flag and hourly rate. An entry is billable when both its
        // project and its task are; its rate is the task's, else the project's, else the default.
        """
        ALTER TABLE projects ADD COLUMN billable INTEGER NOT NULL DEFAULT 1;
        ALTER TABLE projects ADD COLUMN hourly_rate REAL;
        ALTER TABLE tasks ADD COLUMN billable INTEGER NOT NULL DEFAULT 1;
        ALTER TABLE tasks ADD COLUMN hourly_rate REAL;
        """,
    ]

    static func migrate(_ db: Database) throws {
        let current = try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? 0
        guard current < migrations.count else { return }
        try db.transaction {
            for (index, sql) in migrations.enumerated() where index >= current {
                try db.execute(sql)
            }
            try db.execute("PRAGMA user_version = \(migrations.count)")
        }
    }
}
