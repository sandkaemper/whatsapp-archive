import Foundation
import AppKit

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
    @Published var isImportingBackup = false
    @Published var backupImportStatus = ""
    @Published var backupImportResult = ""
    @Published var showBackupImportResult = false

    private let reader: ArchiveReader
    private let archiveURL: URL
    private var searchTask: Task<Void, Never>?
    private var activeChatLoad = UUID()
    private var didStartChatLoad = false

    init() {
        archiveURL = FileManager.default.homeDirectoryForCurrentUser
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

    func importBackup(at backupURL: URL) {
        guard !isImportingBackup else { return }
        isImportingBackup = true
        backupImportStatus = "Chats, Kontakte und Medien werden aus dem Backup extrahiert …"
        backupImportResult = ""

        Task {
            do {
                let projectRoot = Bundle.main.bundleURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let pythonURL = projectRoot.appendingPathComponent(".venv/bin/python")
                let extractorURL = projectRoot.appendingPathComponent("extract_chat_database.py")
                let importerURL = projectRoot.appendingPathComponent("import_chat_archive.py")
                guard FileManager.default.isExecutableFile(atPath: pythonURL.path),
                      FileManager.default.fileExists(atPath: extractorURL.path),
                      FileManager.default.fileExists(atPath: importerURL.path) else {
                    throw BackupImportError("Python-Umgebung oder Importskripte fehlen im Projektordner.")
                }

                _ = try await Self.runPython(
                    pythonURL,
                    scriptURL: extractorURL,
                    arguments: [backupURL.path],
                    progress: { [self] status in self.backupImportStatus = status }
                )
                backupImportStatus = "Chats und Kontaktnamen werden ins Archiv übernommen …"
                _ = try await Self.runPython(pythonURL, scriptURL: importerURL, arguments: [])
                let refreshedChats = try await refreshChats()
                chats = refreshedChats
                if let selectedChat, let refreshed = refreshedChats.first(where: { $0.id == selectedChat.id }) {
                    select(refreshed)
                } else if selectedChat != nil {
                    selectedChat = nil
                    messages = []
                }
                errorMessage = nil
                backupImportResult = "Backup erfolgreich eingelesen. Chats, Nachrichten, Kontaktnamen und verfügbare Medienanhänge sind aktualisiert."
            } catch {
                backupImportResult = "Backup konnte nicht eingelesen werden.\n\n\(error.localizedDescription)"
            }
            isImportingBackup = false
            backupImportStatus = ""
            showBackupImportResult = true
        }
    }

    private func refreshChats() async throws -> [ChatSummary] {
        try await withCheckedThrowingContinuation { continuation in
            reader.loadChats { result in
                continuation.resume(with: result)
            }
        }
    }

    private static func runPython(
        _ pythonURL: URL,
        scriptURL: URL,
        arguments: [String],
        progress: ((String) -> Void)? = nil
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = pythonURL
                process.arguments = ["-u", scriptURL.path] + arguments
                process.standardOutput = output
                process.standardError = output
                do {
                    try process.run()
                    try? output.fileHandleForWriting.close()
                    var data = Data()
                    var lineBuffer = Data()
                    let reader = output.fileHandleForReading
                    while true {
                        let chunk = reader.readData(ofLength: 8_192)
                        guard !chunk.isEmpty else { break }
                        data.append(chunk)
                        lineBuffer.append(chunk)
                        while let newline = lineBuffer.range(of: Data([0x0A])) {
                            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<newline.lowerBound)
                            lineBuffer.removeSubrange(lineBuffer.startIndex..<newline.upperBound)
                            if let line = String(data: lineData, encoding: .utf8), line.hasPrefix("PROGRESS:") {
                                let status = String(line.dropFirst("PROGRESS:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                                DispatchQueue.main.async { progress?(status) }
                            }
                        }
                    }
                    if let line = String(data: lineBuffer, encoding: .utf8), line.hasPrefix("PROGRESS:") {
                        let status = String(line.dropFirst("PROGRESS:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        DispatchQueue.main.async { progress?(status) }
                    }
                    process.waitUntilExit()
                    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard process.terminationStatus == 0 else {
                        continuation.resume(throwing: BackupImportError(text.isEmpty ? "Importskript fehlgeschlagen." : text))
                        return
                    }
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(throwing: error)
                }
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

private struct BackupImportError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}
