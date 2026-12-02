import Foundation
import SQLite3
import DictationCore

/// Reads a memo's title and recording date from Voice Memos' own database
/// (CloudRecordings.db, next to the recordings), read-only. The database
/// isn't a public format, so every column is optional and any failure
/// just means the transcript is named by date instead.
enum VoiceMemosLibrary {
    struct Info {
        var title: String?
        var recorded: Date?
    }

    static var databaseURL: URL { MemoPaths.voiceMemosFolder.appendingPathComponent("CloudRecordings.db") }

    // Seconds between 1970 and 2001, where Core Data counts dates from.
    private static let coreDataEpoch = 978_307_200.0
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func info(fileName: String) -> Info? {
        let path = databaseURL.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let columns = Set(strings(db, "PRAGMA table_info(ZCLOUDRECORDING)", column: 1))
        guard columns.contains("ZPATH") else { return nil }
        // The name shown in the app is in a different column on different
        // versions of macOS; take the first that holds a real title.
        let titleColumns = ["ZCUSTOMLABELFORSORTING", "ZENCRYPTEDTITLE", "ZCUSTOMLABEL"].filter(columns.contains)
        let wanted = titleColumns + (columns.contains("ZDATE") ? ["ZDATE"] : [])
        guard !wanted.isEmpty else { return nil }

        let sql = "SELECT \(wanted.joined(separator: ", ")) FROM ZCLOUDRECORDING "
            + "WHERE ZPATH = ?1 OR ZPATH LIKE ?2 LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, fileName, -1, transient)
        sqlite3_bind_text(stmt, 2, "%/" + fileName, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        var info = Info()
        for (i, name) in wanted.enumerated() {
            let idx = Int32(i)
            if name == "ZDATE" {
                if sqlite3_column_type(stmt, idx) != SQLITE_NULL {
                    info.recorded = Date(timeIntervalSince1970: sqlite3_column_double(stmt, idx) + coreDataEpoch)
                }
            } else if info.title == nil, sqlite3_column_type(stmt, idx) == SQLITE_TEXT,
                      let text = sqlite3_column_text(stmt, idx) {
                // Skip anything that isn't readable text (an encrypted title).
                let raw = String(cString: text)
                guard !raw.contains("\u{FFFD}"),
                      raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
                else { continue }
                let title = MemoText.displayTitle(raw, fallback: "")
                if !title.isEmpty { info.title = title }
            }
        }
        return info
    }

    private static func strings(_ db: OpaquePointer?, _ sql: String, column: Int32) -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let t = sqlite3_column_text(stmt, column) { out.append(String(cString: t)) }
        }
        return out
    }
}
