import Foundation
import GRDB

/// Reads conversations and messages from the macOS Messages database
/// (`~/Library/Messages/chat.db`).
///
/// - The database is opened **read-only**; ReplyLocal never writes to it (NFR-3 / NG5).
/// - Queries accept rows where either `text` or `attributedBody` is populated, so
///   they work on both pre-Tahoe and macOS 26 databases, decoding `attributedBody`
///   on demand.
/// - Open chain: (1) a plain read-only open of the live path; (2) on failure, a
///   `file:...?immutable=1` URI open of the same live path — this skips SQLite's
///   locking protocol entirely, so it can read a live, lock-contended WAL-mode
///   `chat.db` without the cost of (3), the fallback: a full read-only copy in a
///   temp directory. GRDB 7.11.1's `Configuration` never sets `SQLITE_OPEN_URI`;
///   step (2) only works because Apple's system SQLite is compiled with
///   `SQLITE_USE_URI` (verified via `PRAGMA compile_options`; see
///   TECHNICAL_REPORT.md "Known constraints").
/// - Tradeoff of step (2): because the immutable connection never checks
///   locks, a query can succeed while returning a point-in-time-stale view if
///   Messages is actively writing underneath it — acceptable for assembling
///   drafting context, where the model context can just be off by the most
///   recent message or two, but worth knowing if this store is ever reused
///   for something that needs strong consistency.
public final class ChatDBMessageStore: MessageStore, @unchecked Sendable {
    private enum OpenMode: Sendable {
        case live
        case immutable
        case snapshot
    }

    private struct State {
        var dbQueue: DatabaseQueue
        var mode: OpenMode
        var snapshotDirectory: URL?
    }

    /// Guards `state` and `rebuildInProgress`. The store is `Sendable` and
    /// reused across `Task.detached` calls (see `AppState.refreshConversations`
    /// and `AppState.generate`, which can both be querying the same store at
    /// once), and the one-shot rebuild-via-snapshot retry mutates `state` in
    /// place, so all reads/writes of either field are serialized through this
    /// condition rather than relying on `let`. It also doubles as the
    /// wait/wake mechanism for `rebuildInProgress`: a caller that finds a
    /// rebuild already underway calls `wait()` (which atomically releases the
    /// lock while blocked, so it can't deadlock the copying caller) instead of
    /// starting a second, redundant multi-GB copy; the copying caller
    /// `broadcast()`s to every waiter when it finishes, success or failure.
    private let stateCondition = NSCondition()
    private var state: State
    /// True while some caller is inside `Self.makeSnapshot` for this store.
    /// Guarded by `stateCondition`. See its doc comment.
    private var rebuildInProgress = false
    private let livePath: String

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
    ///   - forceImmutable: Skip the plain live open and go straight to the immutable
    ///     URI open. Exists mainly so tests can exercise the immutable-mode path
    ///     deterministically without needing a real WAL-locked `chat.db`.
    ///   - snapshotOnFailure: If the live and immutable opens both fail, retry against a temp copy.
    public init(path: String, forceSnapshot: Bool = false, forceImmutable: Bool = false,
                snapshotOnFailure: Bool = true) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            throw MessageStoreError.databaseUnavailable(path: path)
        }
        self.livePath = path

        if forceSnapshot {
            let dir = try Self.makeSnapshot(of: path)
            do {
                let queue = try Self.openReadOnly(dir.appendingPathComponent("chat.db").path)
                self.state = State(dbQueue: queue, mode: .snapshot, snapshotDirectory: dir)
            } catch {
                try? fm.removeItem(at: dir)
                throw MessageStoreError.underlying(error)
            }
            return
        }

        // (1) Plain read-only open of the live path — skipped when `forceImmutable`.
        var liveOpenError: Error?
        if !forceImmutable {
            do {
                let queue = try Self.openReadOnly(path)
                self.state = State(dbQueue: queue, mode: .live, snapshotDirectory: nil)
                return
            } catch {
                liveOpenError = error
            }
        }

        // (2) Immutable URI open of the same live path (see type-level doc comment).
        do {
            let queue = try Self.openImmutableURI(path)
            self.state = State(dbQueue: queue, mode: .immutable, snapshotDirectory: nil)
            return
        } catch let immutableOpenError {
            // (3) Snapshot copy fallback.
            guard snapshotOnFailure else {
                if !fm.isReadableFile(atPath: path) {
                    throw MessageStoreError.accessDenied(path: path)
                }
                throw MessageStoreError.underlying(liveOpenError ?? immutableOpenError)
            }
            do {
                let dir = try Self.makeSnapshot(of: path)
                do {
                    let queue = try Self.openReadOnly(dir.appendingPathComponent("chat.db").path)
                    self.state = State(dbQueue: queue, mode: .snapshot, snapshotDirectory: dir)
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
        if let dir = state.snapshotDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func openReadOnly(_ path: String) throws -> DatabaseQueue {
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(2.0)
        return try DatabaseQueue(path: path, configuration: config)
    }

    /// `immutable=1` tells SQLite the file (and its `-wal`/`-shm` siblings) won't
    /// change for the life of the connection, which skips the locking protocol
    /// entirely — the mechanism that lets this read a live, WAL-mode `chat.db`
    /// without copying it. Because locking is skipped, a concurrent writer can
    /// still make a mid-query read fail (see `runQuery`'s rebuild-once retry).
    private static func openImmutableURI(_ path: String) throws -> DatabaseQueue {
        let uri = "file:\(Self.percentEscapedForURI(path))?mode=ro&immutable=1"
        var config = Configuration()
        config.readonly = true
        return try DatabaseQueue(path: uri, configuration: config)
    }

    /// Percent-escapes the characters SQLite's URI filename parser treats as
    /// syntax (`%`, `?`, `#`, `&`, `=`) so real-world paths — e.g. a sandboxed
    /// container directory a user renamed to include a `#` — survive being
    /// embedded in a `file:` URI unchanged instead of getting truncated at the
    /// first `#`/`?` or misparsed at a stray `&`/`=`. `%` is escaped first so
    /// it can't double-escape the output of the other substitutions.
    private static func percentEscapedForURI(_ path: String) -> String {
        var escaped = path.replacingOccurrences(of: "%", with: "%25")
        for (character, encoded) in [("?", "%3F"), ("#", "%23"), ("&", "%26"), ("=", "%3D")] {
            escaped = escaped.replacingOccurrences(of: character, with: encoded)
        }
        return escaped
    }

    /// Copies the live path into a fresh temp-dir snapshot and, if that succeeds,
    /// atomically swaps it in as the store's connection — but only if the store is
    /// still in `.immutable` mode. Concurrent callers that all hit a failing query
    /// funnel through a single in-flight copy: the first one to arrive sets
    /// `rebuildInProgress` and actually pays for `Self.makeSnapshot`; any others
    /// that arrive while that's in flight `wait()` on `stateCondition` instead of
    /// starting their own redundant multi-GB copy, then re-check state once woken.
    ///
    /// This is a *bounded-per-call* one-shot, not an unconditional one: once a
    /// rebuild succeeds, `mode` becomes `.snapshot` and this becomes a no-op for
    /// the rest of the store's lifetime. But if `Self.makeSnapshot` itself keeps
    /// failing (e.g. the disk is full), `mode` stays `.immutable`, so a later
    /// failing query will retry the rebuild again — that's intentional degraded
    /// behavior (keep trying to recover) rather than a broken invariant.
    private func rebuildViaSnapshotOnce() throws {
        stateCondition.lock()
        while true {
            guard state.mode == .immutable else {
                // Already rebuilt (by us in a prior loop iteration or by
                // another caller) — nothing left to do.
                stateCondition.unlock()
                return
            }
            if !rebuildInProgress {
                rebuildInProgress = true
                break
            }
            // Someone else is already copying. `wait()` atomically releases
            // the lock while blocked, so the copying caller can still acquire
            // it to publish the result — no deadlock — and re-check the loop
            // condition on wake rather than assuming success.
            stateCondition.wait()
        }
        stateCondition.unlock()

        do {
            let dir = try Self.makeSnapshot(of: livePath)
            do {
                let queue = try Self.openReadOnly(dir.appendingPathComponent("chat.db").path)
                stateCondition.lock()
                state = State(dbQueue: queue, mode: .snapshot, snapshotDirectory: dir)
                rebuildInProgress = false
                stateCondition.broadcast()
                stateCondition.unlock()
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
        } catch {
            stateCondition.lock()
            rebuildInProgress = false
            stateCondition.broadcast()
            stateCondition.unlock()
            throw error
        }
    }

    private func currentState() -> State {
        stateCondition.lock()
        defer { stateCondition.unlock() }
        return state
    }

    /// Runs `body` against the current connection. If the store is in immutable
    /// mode (no locking) and `body` fails with a database-level error — the
    /// expected symptom of a concurrent writer mutating the file mid-read — the
    /// store rebuilds itself once via the snapshot path and retries `body`
    /// exactly once more against the fresh connection.
    private func runQuery<T>(_ body: (Database) throws -> T) throws -> T {
        let snapshot = currentState()
        do {
            return try snapshot.dbQueue.read(body)
        } catch let error as DatabaseError where snapshot.mode == .immutable {
            Diagnostics.log("chatdb: immutable-mode query failed (\(error)); rebuilding via snapshot and retrying once")
            do {
                try rebuildViaSnapshotOnce()
            } catch {
                throw MessageStoreError.underlying(error)
            }
            do {
                return try currentState().dbQueue.read(body)
            } catch {
                throw MessageStoreError.underlying(error)
            }
        } catch {
            throw MessageStoreError.underlying(error)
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
        return try runQuery { db in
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
    }

    public func conversation(id: Int64) throws -> Conversation? {
        try runQuery { db in
            guard let row = try Row.fetchOne(db, sql: Self.singleConversationSQL, arguments: ["chatId": id]) else {
                return nil
            }
            let participants = try self.participants(forChat: id, db: db)
            return self.makeConversation(from: row, participants: participants)
        }
    }

    public func messages(inChat chatID: Int64, limit: Int) throws -> [ChatMessage] {
        let limit = max(0, limit)   // SQLite treats a negative LIMIT as unbounded
        return try runQuery { db in
            let rows = try Row.fetchAll(db, sql: Self.messagesSQL,
                                        arguments: ["chatId": chatID, "limit": limit])
            let messages = rows.map { self.makeMessage(from: $0) }
            // Query is newest-first (so LIMIT keeps the latest N); return chronological.
            return messages.reversed()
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
