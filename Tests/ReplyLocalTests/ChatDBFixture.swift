import Foundation
import GRDB
import ReplyLocalCore

/// Builds a temporary `chat.db`-shaped SQLite database with a known set of
/// conversations and messages, including Tahoe-style rows where the text lives
/// only in `attributedBody`.
enum ChatDBFixture {
    struct Handle {
        static let me = "" // local user has no handle row
        static let alice = "+15551234567"
        static let bob = "bob@example.com"
    }

    /// Creates the fixture DB and returns its path plus the containing temp dir
    /// (delete the dir to clean up).
    static func make() throws -> (path: String, directory: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyLocalFixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("chat.db").path

        let queue = try DatabaseQueue(path: path)
        try queue.write { db in
            try db.execute(sql: schema)
            try seed(db)
        }
        return (path, dir)
    }

    private static let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT,
                           display_name TEXT, service_name TEXT, room_name TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB,
                              date INTEGER, is_from_me INTEGER, handle_id INTEGER, service TEXT,
                              associated_message_type INTEGER, item_type INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        """

    private static func seed(_ db: Database) throws {
        // Handles
        try db.execute(sql: "INSERT INTO handle (ROWID, id, service) VALUES (1, ?, 'iMessage')", arguments: [Handle.alice])
        try db.execute(sql: "INSERT INTO handle (ROWID, id, service) VALUES (2, ?, 'iMessage')", arguments: [Handle.bob])

        // Chats: 1 is a 1:1 with Alice, 2 is a named group with Alice + Bob.
        try db.execute(sql: """
            INSERT INTO chat (ROWID, guid, chat_identifier, display_name, service_name)
            VALUES (1, 'iMessage;-;\(Handle.alice)', ?, '', 'iMessage')
            """, arguments: [Handle.alice])
        try db.execute(sql: """
            INSERT INTO chat (ROWID, guid, chat_identifier, display_name, service_name)
            VALUES (2, 'iMessage;+;chat999', 'chat999', 'Weekend Trip', 'iMessage')
            """)
        try db.execute(sql: "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1)")
        try db.execute(sql: "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (2, 1)")
        try db.execute(sql: "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (2, 2)")

        let base = Date(timeIntervalSinceReferenceDate: 700_000_000) // ~2023

        func date(_ offsetSeconds: Double) -> Int64 {
            AppleDate.rawNanoseconds(from: base.addingTimeInterval(offsetSeconds))
        }

        // chat 1
        try insertMessage(db, rowid: 1, chatID: 1, text: "Hey, are we still on for dinner?",
                          date: date(1), fromMe: false, handleID: 1)
        try insertMessage(db, rowid: 2, chatID: 1, text: "Yes! 7pm?",
                          date: date(2), fromMe: true, handleID: nil)
        // Tahoe-style: text is NULL, content only in attributedBody.
        try insertMessage(db, rowid: 3, chatID: 1, attributedBody: TypedStreamFixture.makeAttributedBody("Perfect, see you then"),
                          date: date(3), fromMe: false, handleID: 1)
        // A tapback (associated_message_type != 0) must be excluded.
        try insertMessage(db, rowid: 4, chatID: 1, text: nil, date: date(4), fromMe: false,
                          handleID: 1, associatedType: 2000)

        // chat 2
        try insertMessage(db, rowid: 5, chatID: 2, text: "Who's driving?",
                          date: date(10), fromMe: false, handleID: 2)
        // A system message (item_type != 0) must be excluded.
        try insertMessage(db, rowid: 6, chatID: 2, text: "Alice named the conversation Weekend Trip",
                          date: date(11), fromMe: false, handleID: 1, itemType: 1)
        try insertMessage(db, rowid: 7, chatID: 2, attributedBody: TypedStreamFixture.makeAttributedBody("I can drive"),
                          date: date(12), fromMe: false, handleID: 1)
    }

    private static func insertMessage(_ db: Database,
                                      rowid: Int64,
                                      chatID: Int64,
                                      text: String? = nil,
                                      attributedBody: Data? = nil,
                                      date: Int64,
                                      fromMe: Bool,
                                      handleID: Int64?,
                                      service: String = "iMessage",
                                      associatedType: Int = 0,
                                      itemType: Int = 0) throws {
        try db.execute(sql: """
            INSERT INTO message
              (ROWID, text, attributedBody, date, is_from_me, handle_id, service, associated_message_type, item_type)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [rowid, text, attributedBody, date, fromMe ? 1 : 0, handleID, service, associatedType, itemType])
        try db.execute(sql: "INSERT INTO chat_message_join (chat_id, message_id) VALUES (?, ?)",
                       arguments: [chatID, rowid])
    }
}
