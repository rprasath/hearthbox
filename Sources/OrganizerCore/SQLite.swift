import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public let message: String
    public var code: Int32 = 0
    public init(message: String, code: Int32 = 0) { self.message = message; self.code = code }
    public var description: String { "SQLite: \(message)" }
    /// The disk holding the index is full (SQLITE_FULL) or could not be written (SQLITE_IOERR).
    public var isDiskFull: Bool { code & 0xff == SQLITE_FULL || message.localizedCaseInsensitiveContains("disk is full") }
}

/// True for a write that failed because the disk is full, from SQLite or the file system.
public func isDiskFullError(_ error: Error) -> Bool {
    if let e = error as? SQLiteError { return e.isDiskFull }
    let ns = error as NSError
    if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
    if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
    if let u = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isDiskFullError(u) }
    return false
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Values that can be bound to a statement.
public enum SQLValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null

    static func from(_ any: Any?) -> SQLValue {
        switch any {
        case nil: return .null
        case let v as Int: return .int(Int64(v))
        case let v as Int64: return .int(v)
        case let v as UInt64: return .int(Int64(bitPattern: v))
        case let v as Double: return .double(v)
        case let v as Date: return .double(v.timeIntervalSince1970)
        case let v as String: return .text(v)
        case let v as Bool: return .int(v ? 1 : 0)
        default: return .null
        }
    }
}

/// One result row, read by column name.
public struct SQLRow {
    let values: [String: SQLValue]

    public func string(_ k: String) -> String? { if case .text(let s) = values[k] { return s }; return nil }
    public func int(_ k: String) -> Int64? {
        switch values[k] { case .int(let i): return i; case .double(let d): return Int64(d); default: return nil }
    }
    public func double(_ k: String) -> Double? {
        switch values[k] { case .double(let d): return d; case .int(let i): return Double(i); default: return nil }
    }
    public func date(_ k: String) -> Date? { double(k).map { Date(timeIntervalSince1970: $0) } }
}

/// Minimal thread-safe SQLite wrapper. All calls are serialized by a lock.
public final class SQLiteDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            throw SQLiteError(message: "cannot open \(path)")
        }
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
    }

    deinit { sqlite3_close(db) }

    private var lastError: String { String(cString: sqlite3_errmsg(db)) }

    @discardableResult
    public func execute(_ sql: String, _ params: [Any?] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw SQLiteError(message: lastError, code: sqlite3_extended_errcode(db)) }
        return Int(sqlite3_changes(db))
    }

    public func query(_ sql: String, _ params: [Any?] = []) throws -> [SQLRow] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rows: [SQLRow] = []
        let cols = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw SQLiteError(message: lastError, code: sqlite3_extended_errcode(db)) }
            var dict: [String: SQLValue] = [:]
            for i in 0..<cols {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: dict[name] = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: dict[name] = .double(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: dict[name] = .text(String(cString: sqlite3_column_text(stmt, i)))
                default: dict[name] = .null
                }
            }
            rows.append(SQLRow(values: dict))
        }
        return rows
    }

    /// Runs `body` inside one transaction; rolls back if it throws.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            _ = try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ params: [Any?]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SQLiteError(message: "\(lastError) in: \(sql)")
        }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch SQLValue.from(p) {
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }
}
