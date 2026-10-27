import CSQLite
import Foundation

enum ArchiveReaderError: LocalizedError {
    case open(String)
    case query(String)

    var errorDescription: String? {
        switch self {
        case .open(let message): ArchiveText.format("Archiv konnte nicht geöffnet werden: %@", message)
        case .query(let message): ArchiveText.format("Archivabfrage fehlgeschlagen: %@", message)
        }
    }
}

final class ArchiveReader {
    private let databaseURL: URL
    private let queue = DispatchQueue(label: "WhatsAppArchive.read-only-database")

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    func loadChats(completion: @escaping (Result<[ChatSummary], Error>) -> Void) {
        queue.async { [databaseURL] in
            let result: Result<[ChatSummary], Error>
            do {
                try Self.ensureMirrorIndex(databaseURL)
                result = Self.withDatabase(databaseURL) { database in
                let accountColumnsExist = Self.hasColumn(database, table: "chats", column: "account_id")
                let accountFields = accountColumnsExist ? "c.account_id, c.account_name" : "'primary', 'Hauptkonto'"
                let sql = """
                SELECT c.id, c.title, c.jid, \(accountFields), c.session_type, COUNT(m.id), MAX(m.sent_at)
                FROM chats AS c
                LEFT JOIN messages AS m ON m.chat_id = c.id
                    AND m.message_type != 6
                    AND m.message_type != 66
                    AND (m.message_type != 10 OR c.session_type = 1)
                WHERE c.session_type != 5
                  AND c.jid NOT LIKE '%@newsletter'
                  AND c.jid NOT IN ('0@status', '0@s.whatsapp.net', 'status@broadcast')
                GROUP BY c.id
                HAVING COUNT(m.id) > 0
                ORDER BY MAX(m.sent_at) DESC, c.title COLLATE NOCASE
                """
                let statement = try Self.prepare(database, sql)
                defer { sqlite3_finalize(statement) }
                var chats: [ChatSummary] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    chats.append(ChatSummary(
                        id: Self.string(statement, 0) ?? "",
                        title: Self.string(statement, 1) ?? ArchiveText.localized("Unbenannter Chat"),
                        jid: Self.string(statement, 2) ?? "",
                        accountID: Self.string(statement, 3) ?? "primary",
                        accountName: ArchiveText.accountName(Self.string(statement, 4) ?? "Hauptkonto"),
                        sessionType: Self.optionalInt(statement, 5),
                        messageCount: Int(sqlite3_column_int64(statement, 6)),
                        latestMessageAt: Self.optionalDate(statement, 7),
                        sourceChatIDs: [Self.string(statement, 0) ?? ""]
                    ))
                }
                return chats
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func ensureMirrorIndex(_ url: URL) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? ArchiveText.localized("Datei fehlt")
            if let database { sqlite3_close(database) }
            throw ArchiveReaderError.open(message)
        }
        defer { sqlite3_close(database) }
        guard hasColumn(database, table: "chats", column: "account_id") else { return }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(
            database,
            "CREATE INDEX IF NOT EXISTS messages_source_stanza_id ON messages(source_stanza_id)",
            nil,
            nil,
            &errorMessage
        )
        guard status == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(database))
            sqlite3_free(errorMessage)
            throw ArchiveReaderError.query(ArchiveText.format("Index für doppelte Kontonachrichten konnte nicht vorbereitet werden: %@", message))
        }
        sqlite3_free(errorMessage)
    }

    func loadMessages(
        chatIDs: [String],
        dateRange: MessageDateRange? = nil,
        before cursor: MessageCursor? = nil,
        aroundMessageID: String? = nil,
        completion: @escaping (Result<[ArchivedMessage], Error>) -> Void
    ) {
        queue.async { [databaseURL] in
            let result = Self.withDatabase(databaseURL) { database in
                guard !chatIDs.isEmpty else { return [ArchivedMessage]() }
                let hasAccountColumns = Self.hasColumn(database, table: "chats", column: "account_id")
                let mirrorPredicate = hasAccountColumns && chatIDs.count > 1
                    ? Self.nonMirroredMessagePredicate : "1"
                let chatPlaceholders = Array(repeating: "?", count: chatIDs.count).joined(separator: ",")
                let chatBindings = chatIDs.map(Binding.text)
                if let aroundMessageID,
                   let anchorDate = try Self.messageDate(database, id: aroundMessageID) {
                    let older = try Self.readMessages(
                        database,
                        sql: Self.messageSelect(database) + " WHERE m.chat_id IN (\(chatPlaceholders)) AND m.message_type != 6 AND m.message_type != 66 AND (m.message_type != 10 OR c.session_type = 1) AND \(mirrorPredicate) AND (m.sent_at < ? OR (m.sent_at = ? AND m.id <= ?)) ORDER BY m.sent_at DESC, m.id DESC LIMIT 100",
                        bindings: chatBindings + [.double(anchorDate.timeIntervalSince1970), .double(anchorDate.timeIntervalSince1970), .text(aroundMessageID)]
                    ).reversed()
                    let newer = try Self.readMessages(
                        database,
                        sql: Self.messageSelect(database) + " WHERE m.chat_id IN (\(chatPlaceholders)) AND m.message_type != 6 AND m.message_type != 66 AND (m.message_type != 10 OR c.session_type = 1) AND \(mirrorPredicate) AND (m.sent_at > ? OR (m.sent_at = ? AND m.id > ?)) ORDER BY m.sent_at ASC, m.id ASC LIMIT 100",
                        bindings: chatBindings + [.double(anchorDate.timeIntervalSince1970), .double(anchorDate.timeIntervalSince1970), .text(aroundMessageID)]
                    )
                    return Array(older) + newer
                }

                var sql = Self.messageSelect(database) + " WHERE m.chat_id IN (\(chatPlaceholders))"
                var bindings: [Binding] = chatBindings
                sql += " AND m.message_type != 6"
                sql += " AND m.message_type != 66"
                sql += " AND (m.message_type != 10 OR c.session_type = 1)"
                sql += " AND \(mirrorPredicate)"
                if let dateRange {
                    sql += " AND m.sent_at >= ? AND m.sent_at < ?"
                    bindings += [.double(dateRange.start.timeIntervalSince1970), .double(dateRange.endExclusive.timeIntervalSince1970)]
                }
                if let cursor {
                    sql += " AND (m.sent_at < ? OR (m.sent_at = ? AND m.id < ?))"
                    bindings += [.double(cursor.date.timeIntervalSince1970), .double(cursor.date.timeIntervalSince1970), .text(cursor.id)]
                }
                sql += " ORDER BY m.sent_at DESC, m.id DESC LIMIT 100"
                return try Self.readMessages(database, sql: sql, bindings: bindings).reversed()
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func searchMessages(_ query: String, completion: @escaping (Result<[MessageSearchResult], Error>) -> Void) {
        queue.async { [databaseURL] in
            let result = Self.withDatabase(databaseURL) { database in
                let mirrorPredicate = Self.hasColumn(database, table: "chats", column: "account_id")
                    ? Self.nonMirroredMessagePredicate : "1"
                let sql = """
                SELECT m.id, c.id, c.title, m.sent_at, m.text
                FROM messages AS m
                JOIN chats AS c ON c.id = m.chat_id
                WHERE (instr(lower(COALESCE(m.text, '')), lower(?)) > 0
                   OR instr(lower(c.title), lower(?)) > 0)
                  AND m.message_type != 6
                  AND m.message_type != 66
                  AND (m.message_type != 10 OR c.session_type = 1)
                  AND COALESCE(c.session_type, -1) != 5
                  AND c.jid NOT LIKE '%@newsletter'
                  AND c.jid NOT IN ('0@status', '0@s.whatsapp.net', 'status@broadcast')
                  AND \(mirrorPredicate)
                ORDER BY m.sent_at DESC, m.id DESC
                LIMIT 100
                """
                let statement = try Self.prepare(database, sql)
                defer { sqlite3_finalize(statement) }
                Self.bind(.text(query), to: statement, at: 1)
                Self.bind(.text(query), to: statement, at: 2)
                var results: [MessageSearchResult] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    results.append(MessageSearchResult(
                        id: Self.string(statement, 0) ?? "",
                        chatID: Self.string(statement, 1) ?? "",
                        chatTitle: Self.string(statement, 2) ?? ArchiveText.localized("Unbenannter Chat"),
                        sentAt: Self.optionalDate(statement, 3),
                        snippet: Self.string(statement, 4) ?? ArchiveText.localized("Nachricht ohne Text")
                    ))
                }
                return results
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func messageSelect(_ database: OpaquePointer) -> String {
        let quoteFields = hasColumn(database, table: "messages", column: "quoted_text")
            ? "m.quoted_text, m.quoted_sender" : "NULL, NULL"
        return "SELECT m.id, m.chat_id, m.sender_jid, m.sender_name, m.sent_at, m.message_type, m.is_from_me, m.text, m.poll_data, \(quoteFields) FROM messages AS m JOIN chats AS c ON c.id = m.chat_id"
    }

    // Stanza IDs are shared between WhatsApp account databases for mirrored
    // conversations. Keep the primary copy, and otherwise keep one stable
    // account copy so those messages never appear twice in the archive UI.
    private static let nonMirroredMessagePredicate = """
    (c.account_id = 'primary' OR NOT EXISTS (
        SELECT 1
        FROM messages AS mirror
        JOIN chats AS mirror_chat ON mirror_chat.id = mirror.chat_id
        WHERE mirror.source_stanza_id = m.source_stanza_id
          AND mirror.source_stanza_id IS NOT NULL
          AND mirror_chat.account_id != c.account_id
          AND (mirror_chat.account_id = 'primary'
               OR (c.account_id != 'primary' AND mirror_chat.account_id < c.account_id))
          AND mirror.sent_at IS NOT NULL AND m.sent_at IS NOT NULL
          AND abs(mirror.sent_at - m.sent_at) < 2
    ))
    """

    private enum Binding {
        case text(String)
        case double(Double)
    }

    private static func withDatabase<T>(_ url: URL, body: (OpaquePointer) throws -> T) -> Result<T, Error> {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? ArchiveText.localized("Datei fehlt")
            if let database { sqlite3_close(database) }
            return .failure(ArchiveReaderError.open(message))
        }
        defer { sqlite3_close(database) }
        do {
            sqlite3_busy_timeout(database, 2_000)
            return .success(try body(database))
        } catch {
            return .failure(error)
        }
    }

    private static func prepare(_ database: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ArchiveReaderError.query(String(cString: sqlite3_errmsg(database)))
        }
        return statement
    }

    private static func hasColumn(_ database: OpaquePointer, table: String, column: String) -> Bool {
        guard let statement = try? prepare(database, "PRAGMA table_info(\(table))") else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if string(statement, 1) == column { return true }
        }
        return false
    }

    private static func bind(_ binding: Binding, to statement: OpaquePointer, at index: Int32) {
        switch binding {
        case .text(let value):
            sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        case .double(let value):
            sqlite3_bind_double(statement, index, value)
        }
    }

    private static func readMessages(_ database: OpaquePointer, sql: String, bindings: [Binding]) throws -> [ArchivedMessage] {
        let statement = try prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        for (offset, binding) in bindings.enumerated() {
            bind(binding, to: statement, at: Int32(offset + 1))
        }
        var messages: [ArchivedMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            messages.append(ArchivedMessage(
                id: string(statement, 0) ?? "",
                chatID: string(statement, 1) ?? "",
                senderJID: string(statement, 2),
                senderName: string(statement, 3),
                sentAt: optionalDate(statement, 4),
                messageType: optionalInt(statement, 5),
                isFromMe: sqlite3_column_int(statement, 6) != 0,
                text: string(statement, 7),
                poll: string(statement, 8).flatMap { try? JSONDecoder().decode(ArchivedPoll.self, from: Data($0.utf8)) },
                quotedText: string(statement, 9),
                quotedSender: string(statement, 10),
                media: []
            ))
        }
        guard !messages.isEmpty else { return messages }

        let placeholders = Array(repeating: "?", count: messages.count).joined(separator: ",")
        let mediaStatement = try prepare(
            database,
            "SELECT message_id,source_media_row_id,local_path,file_size,title " +
                "FROM media_references WHERE message_id IN (\(placeholders)) " +
                "AND local_path IS NOT NULL AND trim(local_path) != '' ORDER BY source_media_row_id"
        )
        defer { sqlite3_finalize(mediaStatement) }
        for (offset, message) in messages.enumerated() {
            bind(.text(message.id), to: mediaStatement, at: Int32(offset + 1))
        }
        var mediaByMessage: [String: [ArchivedMedia]] = [:]
        while sqlite3_step(mediaStatement) == SQLITE_ROW {
            let messageID = string(mediaStatement, 0) ?? ""
            let mediaRowID = sqlite3_column_int64(mediaStatement, 1)
            mediaByMessage[messageID, default: []].append(ArchivedMedia(
                id: "\(messageID):\(mediaRowID)",
                localPath: string(mediaStatement, 2),
                fileSize: optionalInt(mediaStatement, 3).map(Int64.init),
                title: string(mediaStatement, 4)
            ))
        }
        return messages.map { message in
            ArchivedMessage(
                id: message.id,
                chatID: message.chatID,
                senderJID: message.senderJID,
                senderName: message.senderName,
                sentAt: message.sentAt,
                messageType: message.messageType,
                isFromMe: message.isFromMe,
                text: message.text,
                poll: message.poll,
                quotedText: message.quotedText,
                quotedSender: message.quotedSender,
                media: mediaByMessage[message.id] ?? []
            )
        }
    }

    private static func messageDate(_ database: OpaquePointer, id: String) throws -> Date? {
        let statement = try prepare(database, "SELECT sent_at FROM messages WHERE id=? LIMIT 1")
        defer { sqlite3_finalize(statement) }
        bind(.text(id), to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return optionalDate(statement, 0)
    }

    private static func string(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let bytes = sqlite3_column_text(statement, index) else { return nil }
        let length = Int(sqlite3_column_bytes(statement, index))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self)
    }

    private static func optionalInt(_ statement: OpaquePointer, _ index: Int32) -> Int? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, index))
    }

    private static func optionalDate(_ statement: OpaquePointer, _ index: Int32) -> Date? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
    }
}
