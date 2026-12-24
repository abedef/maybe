import Foundation

public struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var id: String
    public var role: Role
    /// Markdown when written by the assistant.
    public var text: String
    /// Everything from the ledger that Claude had seen in this chat when it wrote this.
    public var sources: Set<SharingScope>
    public var createdAt: Double

    public init(id: String = newID(), role: Role, text: String, sources: Set<SharingScope> = [], createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.role = role
        self.text = text
        self.sources = sources
        self.createdAt = createdAt
    }
}

/// A conversation with the AI. It is kept in the ledger file but is not part of the book, so undo leaves it alone.
public struct Chat: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var messages: [ChatMessage]
    public var createdAt: Double

    public init(id: String = newID(), title: String, messages: [ChatMessage] = [], createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.title = title
        self.messages = messages
        self.createdAt = createdAt
    }

    /// Named after its first question, as in the Rails app.
    public init(question: String) {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        self.init(title: line.count > 80 ? line.prefix(79) + "…" : line)
    }
}

extension Chat: Stored {
    static let table = "chats"
    static let columns = ["title", "messages", "created_at"]
    var values: [SQLValue] { [.text(title), .json(messages), .real(createdAt)] }
    init(row: Row) throws {
        try self.init(id: row.text("id"), title: row.text("title"), messages: row.json("messages"), createdAt: row.double("created_at"))
    }
}

extension Store {
    /// Newest first.
    public func chats() throws -> [Chat] {
        let table: Table<Chat> = try read()
        return table.all.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    public func save(_ chat: Chat) throws { try write(Table([chat]), Table()) }
    public func deleteChat(_ id: String) throws { try write(Table(), Table([Chat(id: id, title: "")])) }
}
