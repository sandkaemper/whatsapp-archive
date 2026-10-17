import Foundation

@MainActor
final class ArchiveViewModel: ObservableObject {
    @Published var chats: [ChatSummary] = []
    @Published var searchResults: [MessageSearchResult] = []
    @Published var messages: [ArchivedMessage] = []
    @Published var selectedChat: ChatSummary?
    @Published var searchText = ""
    @Published var isLoadingChats = false
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var highlightedMessageID: String?

    private let reader: ArchiveReader
    private var searchTask: Task<Void, Never>?
    private var activeChatLoad = UUID()
    private var didStartChatLoad = false

    init() {
        let archiveURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite")
        reader = ArchiveReader(databaseURL: archiveURL)
    }

    var archivePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite").path
    }

    func loadChats() {
        guard !didStartChatLoad else { return }
        didStartChatLoad = true
        isLoadingChats = true
        reader.loadChats { [weak self] result in
            guard let self else { return }
            self.isLoadingChats = false
            switch result {
            case .success(let chats):
                self.chats = chats
                self.errorMessage = chats.isEmpty ? "Das Archiv enthält noch keine Chats oder ist nicht erreichbar." : nil
            case .failure(let error):
                self.errorMessage = "\(error.localizedDescription)\n\(self.archivePath)\nImportiere zuerst ChatStorage.sqlite mit dem Importskript."
            }
        }
    }

    func setSearchText(_ value: String) {
        searchText = value
        searchTask?.cancel()
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count >= 2 else {
            searchResults = []
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            reader.searchMessages(normalized) { [weak self] result in
                guard let self, self.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == normalized else { return }
                switch result {
                case .success(let results):
                    self.searchResults = results
                    self.errorMessage = nil
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func select(_ chat: ChatSummary, around messageID: String? = nil) {
        selectedChat = chat
        highlightedMessageID = messageID
        isLoading = true
        errorMessage = nil
        activeChatLoad = UUID()
        let requestID = activeChatLoad
        reader.loadMessages(chatID: chat.id, aroundMessageID: messageID) { [weak self] result in
            guard let self, self.activeChatLoad == requestID else { return }
            self.isLoading = false
            switch result {
            case .success(let messages): self.messages = messages
            case .failure(let error): self.errorMessage = error.localizedDescription
            }
        }
    }

    func loadOlderMessages() {
        guard let selectedChat, let first = messages.first, let date = first.sentAt else { return }
        isLoading = true
        reader.loadOlderMessages(chatID: selectedChat.id, before: MessageCursor(date: date, id: first.id)) { [weak self] result in
            guard let self else { return }
            self.isLoading = false
            switch result {
            case .success(let older):
                let existing = Set(self.messages.map(\.id))
                self.messages = older.filter { !existing.contains($0.id) } + self.messages
            case .failure(let error): self.errorMessage = error.localizedDescription
            }
        }
    }
}
