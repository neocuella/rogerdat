import Foundation
import SQLite3

/// Codex keeps its thread list (state_N.sqlite → threads) and full thread history
/// (thread_history_N.sqlite → thread_items) in SQLite databases, and compresses old thread files
/// (.jsonl.zst). Round Table reads those databases, read-only, and falls back to plain files if absent.
nonisolated enum CodexDatabase {
    struct Thread {
        var id: String
        var title: String
        var updated: Date
    }

    /// Main (non-archived, non-helper) threads that ran in this folder, newest first.
    static func threads(codexHome: String, cwd: String) -> [Thread]? {
        guard let db = database(codexHome: codexHome, prefix: "state_") else { return nil }
        let sql = """
            SELECT id, COALESCE(NULLIF(name, ''), NULLIF(title, ''), first_user_message, ''), updated_at
            FROM threads
            WHERE cwd = ? AND archived = 0 AND (agent_path IS NULL OR agent_path = '')
            ORDER BY updated_at DESC LIMIT 400
            """
        return query(db, sql, [cwd]) { row in
            Thread(id: row.text(0), title: row.text(1), updated: Date(timeIntervalSince1970: Double(row.int(2))))
        }
    }

    /// The latest items of a thread's history (oldest first), as app-server item JSON objects.
    static func items(codexHome: String, threadID: String, limit: Int = 1500) -> [[String: Any]]? {
        guard let db = database(codexHome: codexHome, prefix: "thread_history_") else { return nil }
        let sql = "SELECT item_json FROM thread_items WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT \(limit)"
        let rows = query(db, sql, [threadID]) { row in
            (try? JSONSerialization.jsonObject(with: Data(row.text(0).utf8))) as? [String: Any]
        }
        guard let rows, !rows.isEmpty else { return nil }
        return rows.compactMap { $0 }.reversed()
    }

    /// Where Codex keeps a thread's file (may be compressed .jsonl.zst).
    static func rolloutPath(codexHome: String, threadID: String) -> String? {
        guard let db = database(codexHome: codexHome, prefix: "state_") else { return nil }
        return query(db, "SELECT rollout_path FROM threads WHERE id = ?", [threadID]) { $0.text(0) }?.first
    }

    // MARK: SQLite

    /// The current database: the highest-numbered state_N / thread_history_N file in CODEX_HOME.
    private static func database(codexHome: String, prefix: String) -> String? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: codexHome)) ?? []
        let candidates = files.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".sqlite") }
        func version(_ name: String) -> Int {
            Int(name.dropFirst(prefix.count).dropLast(".sqlite".count)) ?? 0
        }
        guard let best = candidates.max(by: { version($0) < version($1) }) else { return nil }
        return (codexHome as NSString).appendingPathComponent(best)
    }

    struct Row {
        let statement: OpaquePointer
        func text(_ i: Int32) -> String {
            sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
        }
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    }

    private static func query<T>(_ path: String, _ sql: String, _ args: [String], map: (Row) -> T) -> [T]? {
        var db: OpaquePointer?
        let uri = "file:\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1500)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() { sqlite3_bind_text(statement, Int32(i + 1), arg, -1, transient) }
        var out: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW { out.append(map(Row(statement: statement))) }
        return out
    }
}
