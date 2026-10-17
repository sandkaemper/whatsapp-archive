import Foundation

struct ChatSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let jid: String
    let sessionType: Int?
    let messageCount: Int
    let latestMessageAt: Date?
}

struct ArchivedMessage: Identifiable, Hashable {
    let id: String
    let chatID: String
    let senderJID: String?
    let senderName: String?
    let sentAt: Date?
    let messageType: Int?
    let isFromMe: Bool
    let text: String?
    let mediaCount: Int
}

struct MessageSearchResult: Identifiable, Hashable {
    let id: String
    let chatID: String
    let chatTitle: String
    let sentAt: Date?
    let snippet: String
}

struct MessageCursor: Hashable {
    let date: Date
    let id: String
}
