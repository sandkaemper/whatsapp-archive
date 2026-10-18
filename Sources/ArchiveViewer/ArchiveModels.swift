import Foundation

struct ChatSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let jid: String
    let sessionType: Int?
    let messageCount: Int
    let latestMessageAt: Date?
    let sourceChatIDs: [String]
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
    let media: [ArchivedMedia]
}

struct ArchivedMedia: Identifiable, Hashable {
    let id: String
    let localPath: String?
    let fileSize: Int64?
    let title: String?

    var fileURL: URL? {
        guard let localPath, !localPath.hasPrefix("/") else { return nil }
        let components = localPath.split(separator: "/")
        guard !components.isEmpty, !components.contains("..") else { return nil }
        let archiveRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/WhatsAppArchive", isDirectory: true)
            .standardizedFileURL
        let url = components.reduce(archiveRoot) { $0.appendingPathComponent(String($1)) }
            .standardizedFileURL
        return url.path.hasPrefix(archiveRoot.path + "/") ? url : nil
    }

    var displayName: String {
        fileURL?.lastPathComponent ?? title ?? "Anhang"
    }

    var isImage: Bool {
        switch fileURL?.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "tif", "tiff": true
        default: false
        }
    }

    var systemImage: String {
        switch fileURL?.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "tif", "tiff": "photo"
        case "mp4", "mov", "m4v": "video"
        case "opus", "mp3", "m4a", "aac", "wav": "waveform"
        case "pdf": "doc.richtext"
        default: "paperclip"
        }
    }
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

struct MessageDateRange: Hashable {
    let start: Date
    let endExclusive: Date
}
