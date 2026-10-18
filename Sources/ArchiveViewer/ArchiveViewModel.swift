import Foundation
import AppKit

private struct SavedChatMerge: Codable {
    let id: String
    let title: String
    let sourceChatIDs: [String]
}

private struct SavedChatMergeCollection: Codable {
    var merges: [SavedChatMerge] = []
}

@MainActor
final class ArchiveViewModel: ObservableObject {
    @Published var chats: [ChatSummary] = []
    @Published var searchResults: [MessageSearchResult] = []
    @Published var messages: [ArchivedMessage] = []
    @Published var selectedChat: ChatSummary?
    @Published var searchText = ""
    @Published var dateFilterStart = Date()
    @Published var dateFilterEnd = Date()
    @Published private(set) var isDateFilterActive = false
    @Published var isLoadingChats = false
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var highlightedMessageID: String?
    @Published var isImportingBackup = false
    @Published var backupImportStatus = ""
    @Published var backupImportResult = ""
    @Published var showBackupImportResult = false
    @Published var showMergeSheet = false
    @Published var showRestoreConfirmation = false
    @Published private(set) var isPerformingArchiveOperation = false
    @Published private(set) var archiveOperationProgress = 0.0
    @Published var archiveOperationMessage = ""
    @Published var showArchiveOperationResult = false
    private var pendingRestoreURL: URL?

    private let reader: ArchiveReader
    private let archiveURL: URL
    private var sourceChats: [ChatSummary] = []
    private var savedMerges = SavedChatMergeCollection()
    private var searchTask: Task<Void, Never>?
    private var activeChatLoad = UUID()
    private var didStartChatLoad = false
    private var currentDateRange: MessageDateRange?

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
                self.sourceChats = chats
                self.savedMerges = self.readSavedMerges()
                self.chats = Self.applying(self.savedMerges.merges, to: chats)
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

                let extractionReport = try await Self.runPython(
                    pythonURL,
                    scriptURL: extractorURL,
                    arguments: [backupURL.path],
                    progress: { [self] status in self.backupImportStatus = status }
                )
                backupImportStatus = "Chats und Kontaktnamen werden ins Archiv übernommen …"
                let importReport = try await Self.runPython(pythonURL, scriptURL: importerURL, arguments: [])
                let refreshedSourceChats = try await refreshChats()
                sourceChats = refreshedSourceChats
                let refreshedChats = Self.applying(savedMerges.merges, to: refreshedSourceChats)
                chats = refreshedChats
                if let selectedChat, let refreshed = refreshedChats.first(where: { $0.id == selectedChat.id }) {
                    select(refreshed)
                } else if selectedChat != nil {
                    selectedChat = nil
                    messages = []
                }
                errorMessage = nil
                backupImportResult = "Backup erfolgreich eingelesen.\n\n\(importReport)\n\n\(Self.relevantMediaReport(from: extractionReport))"
            } catch {
                backupImportResult = "Backup konnte nicht vollständig eingelesen werden.\n\n\(error.localizedDescription)\n\nDu kannst denselben Import erneut starten. Bereits übernommene Nachrichten werden anhand ihrer stabilen IDs abgeglichen; dadurch entstehen beim Fortsetzen keine Duplikate."
            }
            isImportingBackup = false
            backupImportStatus = ""
            showBackupImportResult = true
        }
    }

    private static func relevantMediaReport(from report: String) -> String {
        report.split(separator: "\n").map(String.init).first(where: { $0.hasPrefix("Medienanhänge:") })
            ?? "Der Medienstatus wurde vom Extraktor nicht ausgegeben."
    }

    func createArchiveBackup(at destination: URL) {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhatsAppArchive-\(UUID().uuidString).zip")
        runArchiveOperation(
            script: "backup_archive.py",
            arguments: [temporaryURL.path],
            success: "Archiv einschließlich Medien und Chat-Zusammenführungen wurde gesichert.",
            copyResultTo: destination,
            removeTemporaryResult: temporaryURL
        )
    }

    func requestArchiveRestore(from source: URL) {
        pendingRestoreURL = source
        showRestoreConfirmation = true
    }

    func restoreArchiveBackup() {
        guard let source = pendingRestoreURL else { return }
        pendingRestoreURL = nil
        runArchiveOperation(script: "restore_archive.py", arguments: [source.path], success: "Archiv wurde wiederhergestellt.")
    }

    private func runArchiveOperation(
        script: String,
        arguments: [String],
        success: String,
        copyResultTo destination: URL? = nil,
        removeTemporaryResult temporaryURL: URL? = nil
    ) {
        guard !isImportingBackup else { return }
        isImportingBackup = true
        isPerformingArchiveOperation = true
        archiveOperationProgress = 0
        backupImportStatus = script == "backup_archive.py" ? "Archiv wird gesichert …" : "Archiv wird wiederhergestellt …"
        Task {
            do {
                let projectRoot = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                let pythonURL = projectRoot.appendingPathComponent(".venv/bin/python")
                let scriptURL = projectRoot.appendingPathComponent(script)
                guard FileManager.default.isExecutableFile(atPath: pythonURL.path), FileManager.default.fileExists(atPath: scriptURL.path) else {
                    throw BackupImportError("Python-Umgebung oder Archivskript fehlt im Projektordner.")
                }
                _ = try await Self.runPython(
                    pythonURL,
                    scriptURL: scriptURL,
                    arguments: arguments,
                    progress: { [self] status in
                        let parts = status.split(separator: ":", maxSplits: 1)
                        if parts.count == 2, let percent = Double(parts[0]) {
                            archiveOperationProgress = min(max(percent / 100, 0), 1)
                            backupImportStatus = String(parts[1])
                        } else {
                            backupImportStatus = status
                        }
                    }
                )
                if let destination, let temporaryURL {
                    let hasScope = destination.startAccessingSecurityScopedResource()
                    defer { if hasScope { destination.stopAccessingSecurityScopedResource() } }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.copyItem(at: temporaryURL, to: destination)
                    try? FileManager.default.removeItem(at: temporaryURL)
                }
                if script == "restore_archive.py" {
                    didStartChatLoad = false
                    selectedChat = nil
                    messages = []
                    loadChats()
                }
                archiveOperationMessage = success
            } catch {
                archiveOperationMessage = "Archivvorgang fehlgeschlagen.\n\n\(error.localizedDescription)"
            }
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
            isImportingBackup = false
            isPerformingArchiveOperation = false
            backupImportStatus = ""
            showArchiveOperationResult = true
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

    func select(_ chat: ChatSummary, around messageID: String? = nil, date aroundDate: Date? = nil) {
        if selectedChat?.id != chat.id || messageID != nil {
            currentDateRange = nil
            isDateFilterActive = false
            let defaultDate = aroundDate ?? chat.latestMessageAt ?? Date()
            dateFilterStart = defaultDate
            dateFilterEnd = defaultDate
        }
        selectedChat = chat
        highlightedMessageID = messageID
        loadSelectedMessages(around: messageID)
    }

    func mergeChats(_ first: ChatSummary, with second: ChatSummary, title: String) {
        let sourceIDs = Array(Set(first.sourceChatIDs + second.sourceChatIDs)).sorted()
        guard sourceIDs.count > 1 else { return }
        let previousMerge = savedMerges.merges.first { $0.id == first.id || $0.id == second.id }
        let merge = SavedChatMerge(
            id: previousMerge?.id ?? UUID().uuidString,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? first.title : title,
            sourceChatIDs: sourceIDs
        )
        let sourceSet = Set(sourceIDs)
        savedMerges.merges.removeAll { !Set($0.sourceChatIDs).isDisjoint(with: sourceSet) }
        savedMerges.merges.append(merge)
        do {
            try writeSavedMerges()
        } catch {
            errorMessage = "Chat-Zusammenführung konnte nicht gespeichert werden: \(error.localizedDescription)"
            return
        }
        chats = Self.applying(savedMerges.merges, to: sourceChats)
        showMergeSheet = false
        if let mergedChat = chats.first(where: { $0.id == merge.id }) { select(mergedChat) }
    }

    func unmergeChat(_ chat: ChatSummary) {
        guard chat.sourceChatIDs.count > 1 else { return }
        savedMerges.merges.removeAll { $0.id == chat.id }
        do {
            try writeSavedMerges()
        } catch {
            errorMessage = "Zusammenführung konnte nicht aufgehoben werden: \(error.localizedDescription)"
            return
        }
        chats = Self.applying(savedMerges.merges, to: sourceChats)
        if let originalChat = chats.first(where: { $0.id == chat.sourceChatIDs[0] }) {
            select(originalChat)
        }
    }

    private func readSavedMerges() -> SavedChatMergeCollection {
        guard let data = try? Data(contentsOf: mergeStoreURL) else { return SavedChatMergeCollection() }
        return (try? JSONDecoder().decode(SavedChatMergeCollection.self, from: data)) ?? SavedChatMergeCollection()
    }

    private func writeSavedMerges() throws {
        let directory = mergeStoreURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(savedMerges)
        try data.write(to: mergeStoreURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mergeStoreURL.path)
    }

    private var mergeStoreURL: URL {
        archiveURL.deletingLastPathComponent().appendingPathComponent("chat-merges.json")
    }

    private static func applying(_ merges: [SavedChatMerge], to sourceChats: [ChatSummary]) -> [ChatSummary] {
        let chatsByID = Dictionary(uniqueKeysWithValues: sourceChats.map { ($0.id, $0) })
        var consumedIDs = Set<String>()
        var result: [ChatSummary] = []
        for merge in merges {
            let members = merge.sourceChatIDs.compactMap { chatsByID[$0] }
            let memberIDs = Set(members.flatMap(\.sourceChatIDs))
            guard members.count > 1, consumedIDs.isDisjoint(with: memberIDs) else { continue }
            consumedIDs.formUnion(memberIDs)
            result.append(ChatSummary(
                id: merge.id,
                title: merge.title,
                jid: members.map(\.jid).joined(separator: ", "),
                sessionType: members.first?.sessionType,
                messageCount: members.reduce(0) { $0 + $1.messageCount },
                latestMessageAt: members.compactMap(\.latestMessageAt).max(),
                sourceChatIDs: members.flatMap(\.sourceChatIDs)
            ))
        }
        result.append(contentsOf: sourceChats.filter { !consumedIDs.contains($0.id) })
        return result.sorted {
            switch ($0.latestMessageAt, $1.latestMessageAt) {
            case let (left?, right?) where left != right: left > right
            case (_?, nil): true
            case (nil, _?): false
            default: $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    func applyDateFilter() {
        guard selectedChat != nil else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: dateFilterStart)
        let end = calendar.startOfDay(for: dateFilterEnd)
        guard end >= start, let endExclusive = calendar.date(byAdding: .day, value: 1, to: end) else { return }
        currentDateRange = MessageDateRange(start: start, endExclusive: endExclusive)
        isDateFilterActive = true
        loadSelectedMessages()
    }

    func clearDateFilter() {
        currentDateRange = nil
        isDateFilterActive = false
        loadSelectedMessages()
    }

    private func loadSelectedMessages(around messageID: String? = nil) {
        guard let selectedChat else { return }
        isLoading = true
        messages = []
        errorMessage = nil
        activeChatLoad = UUID()
        let requestID = activeChatLoad
        reader.loadMessages(chatIDs: selectedChat.sourceChatIDs, dateRange: currentDateRange, aroundMessageID: messageID) { [weak self] result in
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
        reader.loadMessages(
            chatIDs: selectedChat.sourceChatIDs,
            dateRange: currentDateRange,
            before: MessageCursor(date: date, id: first.id)
        ) { [weak self] result in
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
