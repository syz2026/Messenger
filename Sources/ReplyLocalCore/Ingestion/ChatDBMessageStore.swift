import Foundation
import GRDB

/// Reads conversations and messages from the macOS Messages database
/// (`~/Library/Messages/chat.db`).
///
/// - The database is opened **read-only**; ReplyLocal never writes to it (NFR-3 / NG5).
/// - Queries accept rows where either `text` or `attributedBody` is populated, so
///   they work on both pre-Tahoe and macOS 26 databases, decoding `attributedBody`
///   on demand.
/// - If the live database can't be opened (e.g. WAL locking), the store falls back
///   to a read-only copy in a temp directory.
public final class ChatDBMessageStore: MessageStore, @unchecked Sendable {
    private let dbQueue: DatabaseQueue
    private let snapshotDirectory: URL?

    /// Default Messages database location for the current user.
    public static var defaultPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/Messages/chat.db")
    }

    public convenience init(snapshotOnFailure: Bool = true) throws {
        try self.init(path: Self.defaultPath, forceSnapshot: false, snapshotOnFailure: snapshotOnFailure)
    }

    /// - Parameters:
    ///   - path: Path to a `chat.db` file.
    ///   - forceSnapshot: Always read from a temp copy (safest for a live DB; slower).
    ///   - snapshotOnFailure: If a live read-only open fails, retry against a temp copy.
    public init(path: String, forceSnapshot: Bool = false, snapshotOnFailure: Bool = true) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            throw MessageStoreError.databaseUnavailable(path: path)
        }

        func open(_ p: String) throws -> DatabaseQueue {
            var config = Configuration()
            config.readonly = true
            config.busyMode = .timeout(2.0)
            return try DatabaseQueue(path: p, configuration: config)
        }

        if forceSnapshot {
            let dir = try Self.makeSnapshot(of: path)
            self.snapshotDirectory = dir
            do {
                self.dbQueue = try open(dir.appendingPathComponent("chat.db").path)
            } catch {
                try? fm.removeItem(at: dir)
                throw MessageStoreError.underlying(error)
            }
            return
        }

        do {
            self.dbQueue = try open(path)
            self.snapshotDirectory = nil
        } catch {
            guard snapshotOnFailure else {
                if !fm.isReadableFile(atPath: path) {
                    throw MessageStoreError.accessDenied(path: path)
                }
                throw MessageStoreError.underlying(error)
            }
            // Retry against a snapshot copy.
            do {
                let dir = try Self.makeSnapshot(of: path)
                do {
                    self.dbQueue = try open(dir.appendingPathComponent("chat.db").path)
                    self.snapshotDirectory = dir
                } catch {
                    // init is throwing, so deinit won't run — clean up the temp copy here.
                    try? fm.removeItem(at: dir)
                    throw error
                }
            } catch {
                if !fm.isReadableFile(atPath: path) {
                    throw MessageStoreError.accessDenied(path: path)
                }
                throw MessageStoreError.underlying(error)
            }
        }
    }

    deinit {
        if let snapshotDirectory {
            try? FileManager.default.removeItem(at: snapshotDirectory)
        }
    }

    /// Copies `chat.db` (and its `-wal`/`-shm` siblings, if present) into a temp
    /// directory so it can be opened without contending with the live database.
    private static func makeSnapshot(of path: String) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("ReplyLocal-chatdb-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: path)
        try fm.copyItem(at: source, to: dir.appendingPathComponent("chat.db"))
        for suffix in ["-wal", "-shm"] {
            let sibling = URL(fileURLWithPath: path + suffix)
            if fm.fileExists(atPath: sibling.path) {
                try? fm.copyItem(at: sibling, to: dir.appendingPathComponent("chat.db" + suffix))
            }
        }
        return dir
    }

    // MARK: - MessageStore

    public func recentConversations(limit: Int) throws -> [Conversation] {
        let limit = max(0, limit)   // SQLite treats a negative LIMIT as unbounded
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(db, sql: Self.recentConversationsSQL, arguments: ["limit": limit])
                var seen = Set<Int64>()
                var conversations: [Conversation] = []
                for row in rows {
                    let chatID: Int64 = row["chatId"] ?? -1
                    guard chatID >= 0, !seen.contains(chatID) else { continue }
                    seen.insert(chatID)
                    let participants = try self.participants(forChat: chatID, db: db)
                    conversations.append(self.makeConversation(from: row, participants: participants))
                }
                return conversations
            }
        } catch {
            throw MessageStoreError.underlying(error)
        }
    }

    public func conversation(id: Int64) throws -> Conversation? {
        do {
            return try dbQueue.read { db in
                guard let row = try Row.fetchOne(db, sql: Self.singleConversationSQL, arguments: ["chatId": id]) else {
                    return nil
                }
                let participants = try self.participants(forChat: id, db: db)
                return self.makeConversation(from: row, participants: participants)
            }
        } catch {
            throw MessageStoreError.underlying(error)
        }
    }

    public func messages(inChat chatID: Int64, limit: Int) throws -> [ChatMessage] {
        let limit = max(0, limit)   // SQLite treats a negative LIMIT as unbounded
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(db, sql: Self.messagesSQL,
                                            arguments: ["chatId": chatID, "limit": limit])
                let messages = rows.map { self.makeMessage(from: $0) }
                // Query is newest-first (so LIMIT keeps the latest N); return chronological.
                return messages.reversed()
            }
        } catch {
            throw MessageStoreError.underlying(error)
        }
    }

    // MARK: - Row mapping

    private func makeConversation(from row: Row, participants: [Participant]) -> Conversation {
        let chatID: Int64 = row["chatId"] ?? -1
        let lastDateRaw: Int64? = row["lastDate"]
        let lastFromMe: Int64? = row["lastFromMe"]
        let preview = Self.extractText(text: row["lastText"], body: row["lastBody"])
        return Conversation(
            id: chatID,
            guid: row["guid"] ?? "",
            chatIdentifier: row["chatIdentifier"] ?? "",
            displayName: row["displayName"],
            participants: participants,
            service: row["service"],
            lastMessageDate: lastDateRaw.map(AppleDate.date(fromRaw:)),
            lastMessagePreview: preview.isEmpty ? nil : preview,
            lastMessageDirection: lastFromMe.map { $0 == 1 ? .outgoing : .incoming }
        )
    }

    private func makeMessage(from row: Row) -> ChatMessage {
        let fromMe: Int64 = row["isFromMe"] ?? 0
        let raw: Int64 = row["date"] ?? 0
        let handle: String? = row["handle"]
        return ChatMessage(
            id: row["msgId"] ?? 0,
            text: Self.extractText(text: row["text"], body: row["body"]),
            date: AppleDate.date(fromRaw: raw),
            direction: fromMe == 1 ? .outgoing : .incoming,
            senderHandle: fromMe == 1 ? nil : handle,
            service: row["service"]
        )
    }

    private func participants(forChat chatID: Int64, db: Database) throws -> [Participant] {
        let rows = try Row.fetchAll(db, sql: Self.participantsSQL, arguments: ["chatId": chatID])
        return rows.compactMap { row -> Participant? in
            guard let handle: String = row["handle"], !handle.isEmpty else { return nil }
            return Participant(handle: handle)
        }
    }

    /// Prefer `text`; fall back to decoding `attributedBody` (Tahoe).
    static func extractText(text: String?, body: Data?) -> String {
        if let text, !text.isEmpty { return text }
        if let body, !body.isEmpty { return AttributedBodyDecoder.decode(body) ?? "" }
        return ""
    }

    // MARK: - SQL

    private static let messageFilter = """
        (m.text IS NOT NULL OR m.attributedBody IS NOT NULL)
        AND m.associated_message_type = 0
        AND m.item_type = 0
        """

    static let recentConversationsSQL = """
        SELECT
            c.ROWID            AS chatId,
            c.guid             AS guid,
            c.chat_identifier  AS chatIdentifier,
            c.display_name     AS displayName,
            c.service_name     AS service,
            m.text             AS lastText,
            m.attributedBody   AS lastBody,
            m.date             AS lastDate,
            m.is_from_me       AS lastFromMe
        FROM chat c
        JOIN chat_message_join cmj ON cmj.chat_id = c.ROWID
        JOIN message m ON m.ROWID = cmj.message_id
        JOIN (
            SELECT cmj2.chat_id AS chat_id, MAX(m2.date) AS maxDate
            FROM chat_message_join cmj2
            JOIN message m2 ON m2.ROWID = cmj2.message_id
            WHERE \(messageFilter.replacingOccurrences(of: "m.", with: "m2."))
            GROUP BY cmj2.chat_id
        ) latest ON latest.chat_id = c.ROWID AND m.date = latest.maxDate
        WHERE \(messageFilter)
        ORDER BY m.date DESC
        LIMIT :limit
        """

    static let singleConversationSQL = """
        SELECT
            c.ROWID            AS chatId,
            c.guid             AS guid,
            c.chat_identifier  AS chatIdentifier,
            c.display_name     AS displayName,
            c.service_name     AS service,
            m.text             AS lastText,
            m.attributedBody   AS lastBody,
            m.date             AS lastDate,
            m.is_from_me       AS lastFromMe
        FROM chat c
        LEFT JOIN chat_message_join cmj ON cmj.chat_id = c.ROWID
        LEFT JOIN message m ON m.ROWID = cmj.message_id
            AND m.date = (
                SELECT MAX(m2.date)
                FROM chat_message_join cmj2
                JOIN message m2 ON m2.ROWID = cmj2.message_id
                WHERE cmj2.chat_id = c.ROWID AND \(messageFilter.replacingOccurrences(of: "m.", with: "m2."))
            )
        WHERE c.ROWID = :chatId
        LIMIT 1
        """

    static let messagesSQL = """
        SELECT
            m.ROWID          AS msgId,
            m.date           AS date,
            m.is_from_me     AS isFromMe,
            m.text           AS text,
            m.attributedBody AS body,
            m.service        AS service,
            h.id             AS handle
        FROM message m
        JOIN chat_message_join cmj ON m.ROWID = cmj.message_id
        LEFT JOIN handle h ON m.handle_id = h.ROWID
        WHERE cmj.chat_id = :chatId AND \(messageFilter)
        ORDER BY m.date DESC
        LIMIT :limit
        """

    static let participantsSQL = """
        SELECT h.id AS handle
        FROM chat_handle_join chj
        JOIN handle h ON h.ROWID = chj.handle_id
        WHERE chj.chat_id = :chatId
        """
}
