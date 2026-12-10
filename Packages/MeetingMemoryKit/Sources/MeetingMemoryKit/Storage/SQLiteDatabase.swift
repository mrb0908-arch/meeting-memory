import Foundation
import SQLite3

public enum SQLiteError: Error, LocalizedError {
    case open(String)
    case prepare(String, sql: String)
    case step(String, sql: String)
    case bind(String)

    public var errorDescription: String? {
        switch self {
        case .open(let message): return "Could not open the database: \(message)"
        case .prepare(let message, let sql): return "Database statement failed (\(message)): \(sql.prefix(120))"
        case .step(let message, let sql): return "Database write failed (\(message)): \(sql.prefix(120))"
        case .bind(let message): return "Database value could not be stored: \(message)"
        }
    }
}

/// A value that can be bound to a SQLite statement parameter.
public enum SQLValue: Sendable, Hashable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

public protocol SQLBindable {
    var sqlValue: SQLValue { get }
}

extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .integer(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .real(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .integer(self ? 1 : 0) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension Date: SQLBindable { public var sqlValue: SQLValue { .real(timeIntervalSince1970) } }
extension UUID: SQLBindable { public var sqlValue: SQLValue { .text(uuidString) } }
extension SQLValue: SQLBindable { public var sqlValue: SQLValue { self } }

/// Read access to the current row of a statement.
public struct SQLRow {
    fileprivate let statement: OpaquePointer

    public func isNull(_ index: Int32) -> Bool {
        sqlite3_column_type(statement, index) == SQLITE_NULL
    }

    public func string(_ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    public func optionalString(_ index: Int32) -> String? {
        isNull(index) ? nil : string(index)
    }

    public func double(_ index: Int32) -> Double {
        sqlite3_column_double(statement, index)
    }

    public func optionalDouble(_ index: Int32) -> Double? {
        isNull(index) ? nil : double(index)
    }

    public func int64(_ index: Int32) -> Int64 {
        sqlite3_column_int64(statement, index)
    }

    public func int(_ index: Int32) -> Int {
        Int(sqlite3_column_int64(statement, index))
    }

    public func bool(_ index: Int32) -> Bool {
        sqlite3_column_int64(statement, index) != 0
    }

    public func date(_ index: Int32) -> Date {
        Date(timeIntervalSince1970: double(index))
    }

    public func optionalDate(_ index: Int32) -> Date? {
        isNull(index) ? nil : date(index)
    }

    public func uuid(_ index: Int32) -> UUID {
        UUID(uuidString: string(index)) ?? UUID()
    }

    public func data(_ index: Int32) -> Data? {
        guard !isNull(index) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0, let bytes = sqlite3_column_blob(statement, index) else { return Data() }
        return Data(bytes: bytes, count: count)
    }
}

private let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A small, thread-safe wrapper around one SQLite connection.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError.open(message)
        }
        handle = db
        sqlite3_busy_timeout(db, 5_000)
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL")
        }
        try execute("PRAGMA foreign_keys = ON")
    }

    public static func inMemory() throws -> SQLiteDatabase {
        try SQLiteDatabase(path: ":memory:")
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    private var errorMessage: String {
        guard let handle else { return "closed" }
        return String(cString: sqlite3_errmsg(handle))
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError.prepare(errorMessage, sql: sql)
        }
        return statement
    }

    private func bind(_ parameters: [SQLBindable?], to statement: OpaquePointer) throws {
        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let value = parameter?.sqlValue ?? .null
            let result: Int32
            switch value {
            case .null:
                result = sqlite3_bind_null(statement, index)
            case .integer(let number):
                result = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                result = sqlite3_bind_double(statement, index, number)
            case .text(let text):
                result = sqlite3_bind_text(statement, index, text, -1, transientDestructor)
            case .blob(let data):
                result = data.withUnsafeBytes { buffer -> Int32 in
                    if buffer.count == 0 {
                        return sqlite3_bind_zeroblob(statement, index, 0)
                    }
                    return sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), transientDestructor)
                }
            }
            guard result == SQLITE_OK else { throw SQLiteError.bind(errorMessage) }
        }
    }

    /// Runs a statement that returns no rows we care about.
    public func execute(_ sql: String, _ parameters: [SQLBindable?] = []) throws {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(parameters, to: statement)
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        guard result == SQLITE_DONE else { throw SQLiteError.step(errorMessage, sql: sql) }
    }

    /// Runs several statements separated by semicolons (schema scripts).
    public func executeScript(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(error)
            throw SQLiteError.step(message, sql: sql)
        }
    }

    public func query<T>(_ sql: String, _ parameters: [SQLBindable?] = [], _ map: (SQLRow) throws -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(parameters, to: statement)
        var rows: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                rows.append(try map(SQLRow(statement: statement)))
            } else if result == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.step(errorMessage, sql: sql)
            }
        }
        return rows
    }

    public func scalarInt(_ sql: String, _ parameters: [SQLBindable?] = []) throws -> Int64? {
        try query(sql, parameters) { $0.isNull(0) ? nil : $0.int64(0) }.first ?? nil
    }

    public var lastInsertRowID: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

// MARK: - Float vector helpers

public enum VectorCoding {
    public static func data(from vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func vector(from data: Data?) -> [Float]? {
        guard let data, !data.isEmpty, data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }
}
