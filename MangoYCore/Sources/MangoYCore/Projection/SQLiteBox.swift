import Foundation
import SQLite3

/// 系统 `libsqlite3` 的薄封装（**不引 GRDB/SQLite.swift**：SPM 依赖会破坏零配置编译，见 P1 §3）。
///
/// 只提供够用的一层：执行语句、绑定参数、取行、事务。类型映射故意很窄——
/// 投影层不需要 blob、不需要自定义排序规则，窄接口换来的是一眼能读完的代码。
final class SQLiteBox {
    private var handle: OpaquePointer?

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开"
            sqlite3_close_v2(db)
            throw SQLiteError.open(message: message, path: path)
        }
        handle = db
        // WAL：读不挡写、写不挡读；崩溃后靠 -wal 回放，比 rollback journal 稳。
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA synchronous=NORMAL;")
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    // MARK: - 执行

    func execute(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        guard rc == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorPointer)
            throw SQLiteError.exec(message: message, sql: sql)
        }
    }

    func run(_ sql: String, _ binds: [SQLValue] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(binds, to: statement, sql: sql)
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.step(message: String(cString: sqlite3_errmsg(handle)), sql: sql)
        }
    }

    func rows(_ sql: String, _ binds: [SQLValue] = []) throws -> [[SQLValue]] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(binds, to: statement, sql: sql)

        var result: [[SQLValue]] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw SQLiteError.step(message: String(cString: sqlite3_errmsg(handle)), sql: sql)
            }
            let count = sqlite3_column_count(statement)
            var row: [SQLValue] = []
            row.reserveCapacity(Int(count))
            for index in 0..<count {
                row.append(value(statement, at: index))
            }
            result.append(row)
        }
        return result
    }

    func scalar(_ sql: String, _ binds: [SQLValue] = []) throws -> SQLValue {
        try rows(sql, binds).first?.first ?? .null
    }

    /// 事务：出错一律回滚再抛。投影的所有写操作都必须包在这里——
    /// 崩在半个事务上，下次启动看到的 `last_seq` 会谎报进度。
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    // MARK: - 内部

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError.prepare(message: String(cString: sqlite3_errmsg(handle)), sql: sql)
        }
        return statement
    }

    private func bind(_ values: [SQLValue], to statement: OpaquePointer, sql: String) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, index)
            case .int(let number):
                rc = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                rc = sqlite3_bind_double(statement, index, number)
            case .text(let string):
                rc = sqlite3_bind_text(statement, index, string, -1, Self.transient)
            }
            guard rc == SQLITE_OK else {
                throw SQLiteError.bind(message: String(cString: sqlite3_errmsg(handle)), sql: sql, index: offset + 1)
            }
        }
    }

    private func value(_ statement: OpaquePointer, at index: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            return .text(String(cString: sqlite3_column_text(statement, index)))
        case SQLITE_NULL:
            return .null
        default:
            return .null
        }
    }

    /// SQLITE_TRANSIENT 在 Swift 里没法直接写，官方推荐写成 -1 转换。
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

enum SQLValue: Equatable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)

    var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .real(let value): return Int64(value)
        case .text(let value): return Int64(value)
        case .null: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .real(let value): return value
        case .text(let value): return Double(value)
        case .null: return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .text(let value): return value
        case .int(let value): return String(value)
        case .real(let value): return String(value)
        case .null: return nil
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

enum SQLiteError: Error, CustomStringConvertible {
    case open(message: String, path: String)
    case exec(message: String, sql: String)
    case prepare(message: String, sql: String)
    case step(message: String, sql: String)
    case bind(message: String, sql: String, index: Int)

    var description: String {
        switch self {
        case .open(let message, let path): return "打开数据库失败 \(path)：\(message)"
        case .exec(let message, let sql): return "SQL 执行失败：\(message) — \(sql)"
        case .prepare(let message, let sql): return "SQL 预编译失败：\(message) — \(sql)"
        case .step(let message, let sql): return "SQL 步进失败：\(message) — \(sql)"
        case .bind(let message, let sql, let index): return "SQL 参数 \(index) 绑定失败：\(message) — \(sql)"
        }
    }
}
