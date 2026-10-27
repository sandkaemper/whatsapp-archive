import Foundation

enum ArchiveStorageLocation {
    static let defaultsKey = "archiveStoragePath"

    static var rootURL: URL {
        if let savedPath = UserDefaults.standard.string(forKey: defaultsKey), !savedPath.isEmpty {
            return URL(fileURLWithPath: savedPath, isDirectory: true).standardizedFileURL
        }
        let fileManager = FileManager.default
        let legacy = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/WhatsAppArchive", isDirectory: true)
        if fileManager.fileExists(atPath: legacy.appendingPathComponent("Archive/whatsapp-archive.sqlite").path) {
            return legacy
        }
        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WhatsAppArchive/ArchiveData", isDirectory: true)
    }
}

struct ChatSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let jid: String
    let accountID: String
    let accountName: String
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
    let poll: ArchivedPoll?
    let quotedText: String?
    let quotedSender: String?
    let media: [ArchivedMedia]

    var isProtobufOnlyContainer: Bool {
        let hasText = !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !hasText && !media.isEmpty && media.allSatisfy(\.isProtobuf)
    }
}

struct ArchivedPoll: Hashable, Decodable {
    let question: String
    let options: [String]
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
        let archiveRoot = ArchiveStorageLocation.rootURL
        let url = components.reduce(archiveRoot) { $0.appendingPathComponent(String($1)) }
            .standardizedFileURL
        return url.path.hasPrefix(archiveRoot.path + "/") ? url : nil
    }

    var displayName: String {
        fileURL?.lastPathComponent ?? title ?? ArchiveText.localized("Anhang")
    }

    var isImage: Bool {
        switch fileURL?.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "tif", "tiff": true
        default: false
        }
    }

    var isVoiceMessage: Bool {
        fileURL?.pathExtension.lowercased() == "opus"
    }

    var isProtobuf: Bool {
        let ext = fileURL?.pathExtension ?? URL(fileURLWithPath: title ?? "").pathExtension
        return ext.lowercased() == "protobuf"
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
