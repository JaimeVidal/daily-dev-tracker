import Foundation
import SQLite3

public enum SQLiteError: Error, Sendable {
    case openFailed(String, Int32)
    case prepareFailed(String, Int32)
}

public final class SQLiteReader {
    private var db: OpaquePointer?

    public init(path: String) throws {
        var handle: OpaquePointer?
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let encoded = url.absoluteString
        let immutableURI = "\(encoded)?mode=ro&immutable=1"

        let rc1 = sqlite3_open_v2(immutableURI, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        if rc1 == SQLITE_OK, let opened = handle {
            self.db = opened
            return
        }
        if let h = handle {
            sqlite3_close(h)
            handle = nil
        }

        let rc2 = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        if rc2 == SQLITE_OK, let opened = handle {
            self.db = opened
            return
        }
        if let h = handle {
            sqlite3_close(h)
        }
        throw SQLiteError.openFailed(path, rc2)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func query(
        _ sql: String,
        bindings: [String] = [],
        rowHandler: (OpaquePointer) -> Void
    ) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            throw SQLiteError.prepareFailed(sql, rc)
        }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, value) in bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(idx + 1), value, -1, transient)
        }

        while sqlite3_step(statement) == SQLITE_ROW {
            rowHandler(statement)
        }
    }

    public static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        if let cStr = sqlite3_column_text(stmt, index) {
            return String(cString: cStr)
        }
        if let bytes = sqlite3_column_blob(stmt, index) {
            let length = Int(sqlite3_column_bytes(stmt, index))
            let data = Data(bytes: bytes, count: length)
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    public static func columnData(_ stmt: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let length = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: bytes, count: length)
    }

    public static func columnInt(_ stmt: OpaquePointer, index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }
}
