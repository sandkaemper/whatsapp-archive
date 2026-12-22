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

private struct SavedAccountNames: Codable {
    var names: [String: String] = [:]
    var defaultAccountID: String?
}

private struct SavedChatNames: Codable {
    var names: [String: String] = [:]
}

@MainActor
final class ArchiveViewModel: ObservableObject {
    @Published var chats: [ChatSummary] = []
    @Published var selectedAccountID = "primary"
    @Published var defaultAccountID = "primary"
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
    @Published var isImportingBackup = false {
        didSet {
            if oldValue != isImportingBackup {
                UpdateController.shared.archiveOperationChanged(isRunning: isImportingBackup)
            }
        }
    }
    @Published var backupImportStatus = ""
    @Published private(set) var backupImportProgress = 0.0
    @Published var backupImportResult = ""
    @Published var showBackupImportResult = false
    @Published var showMergeSheet = false
    @Published var showSettings = false
    @Published var accountNameDraft: [String: String] = [:]
    @Published var accountNamesSaveMessage: String?
    @Published var showRestoreConfirmation = false
    @Published private(set) var isPerformingArchiveOperation = false
    @Published private(set) var archiveOperationProgress = 0.0
    @Published var archiveOperationMessage = ""
    @Published var showArchiveOperationResult = false
    @Published private(set) var archiveStoragePath = ArchiveStorageLocation.rootURL.path
    private var pendingRestoreURL: URL?

    private var reader: ArchiveReader { ArchiveReader(databaseURL: archiveURL) }
    private var archiveURL: URL {
        ArchiveStorageLocation.rootURL.appendingPathComponent("Archive/whatsapp-archive.sqlite")
    }
    private var sourceChats: [ChatSummary] = []
    private var savedMerges = SavedChatMergeCollection()
    private var savedAccountNames = SavedAccountNames()
    private var savedChatNames = SavedChatNames()
    private var searchTask: Task<Void, Never>?
    private var activeChatLoad = UUID()
    private var didStartChatLoad = false
    private var currentDateRange: MessageDateRange?

    var accountChoices: [(id: String, name: String)] {
        Dictionary(chats.filter { $0.accountID != "merged" }.map { ($0.accountID, $0.accountName) }, uniquingKeysWith: { first, _ in first })
            .map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var visibleChats: [ChatSummary] {
        chats.filter { $0.accountID == selectedAccountID || $0.accountID == "merged" }
    }

    init() {}

    var archivePath: String {
        archiveURL.path
    }

    func changeArchiveStorageLocation(to selectedURL: URL) {
        let destination = selectedURL.standardizedFileURL
        let source = ArchiveStorageLocation.rootURL.standardizedFileURL
        guard destination != source else { return }
        let sourcePath = source.path.hasSuffix("/") ? source.path : source.path + "/"
        let destinationPath = destination.path.hasSuffix("/") ? destination.path : destination.path + "/"
        guard !sourcePath.hasPrefix(destinationPath), !destinationPath.hasPrefix(sourcePath) else {
            archiveOperationMessage = ArchiveText.localized("Der neue Archivordner darf nicht innerhalb des bisherigen Archivordners liegen und umgekehrt nicht dessen übergeordnetes Verzeichnis sein.")
            showArchiveOperationResult = true
            return
        }

        let fileManager = FileManager.default
        let items = ["Archive", "Media", "Imports"]
        let existingItems = items.filter {
            fileManager.fileExists(atPath: source.appendingPathComponent($0).path)
        }
        let conflictingItems = existingItems.filter {
            fileManager.fileExists(atPath: destination.appendingPathComponent($0).path)
        }
        guard conflictingItems.isEmpty else {
            archiveOperationMessage = ArchiveText.format("Im Zielordner gibt es bereits Archivdaten (%@). Wähle bitte einen leeren Ordner.", conflictingItems.joined(separator: ", "))
            showArchiveOperationResult = true
            return
        }

        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var moved: [(from: URL, to: URL)] = []
            do {
                for item in existingItems {
                    let oldURL = source.appendingPathComponent(item)
                    let newURL = destination.appendingPathComponent(item)
                    try fileManager.moveItem(at: oldURL, to: newURL)
                    moved.append((oldURL, newURL))
                }
            } catch {
                for item in moved.reversed() {
                    try? fileManager.moveItem(at: item.to, to: item.from)
                }
                throw error
            }

            UserDefaults.standard.set(destination.path, forKey: ArchiveStorageLocation.defaultsKey)
            archiveStoragePath = destination.path
            didStartChatLoad = false
            selectedChat = nil
            messages = []
            chats = []
            sourceChats = []
            loadChats()
            archiveOperationMessage = existingItems.isEmpty
                ? ArchiveText.localized("Der Archivspeicherort wurde geändert. Neue Importe und Medien werden dort abgelegt.")
                : ArchiveText.localized("Der Archivspeicherort wurde geändert und vorhandene Archivdaten wurden verschoben.")
        } catch {
            archiveOperationMessage = ArchiveText.format("Der Archivspeicherort konnte nicht geändert werden.\n\n%@", error.localizedDescription)
        }
        showArchiveOperationResult = true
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
                self.savedAccountNames = self.readAccountNames()
                self.savedChatNames = self.readChatNames()
                self.chats = self.withAccountNames(Self.applying(self.savedMerges.merges, to: chats))
                self.applySavedDefaultAccount()
                self.errorMessage = chats.isEmpty ? ArchiveText.localized("Das Archiv enthält noch keine Chats oder ist nicht erreichbar.") : nil
            case .failure(let error):
                self.errorMessage = ArchiveText.format("%@\n%@\nImportiere zuerst ChatStorage.sqlite mit dem Importskript.", error.localizedDescription, self.archivePath)
            }
        }
    }

    func importBackup(at backupURL: URL) {
        guard !isImportingBackup else { return }
        isImportingBackup = true
        backupImportProgress = 0
        backupImportStatus = ArchiveText.localized("Chats, Kontakte und Medien werden aus dem Backup extrahiert …")
        backupImportResult = ""

        Task {
            do {
                let supportRoot = Self.helperRoot
                let pythonURL = supportRoot.appendingPathComponent(".venv/bin/python")
                let extractorURL = supportRoot.appendingPathComponent("extract_chat_database.py")
                let importerURL = supportRoot.appendingPathComponent("import_chat_archive.py")
                guard FileManager.default.isExecutableFile(atPath: pythonURL.path),
                      FileManager.default.fileExists(atPath: extractorURL.path),
                      FileManager.default.fileExists(atPath: importerURL.path) else {
                    throw BackupImportError(ArchiveText.localized("Python-Umgebung oder Importskripte fehlen. Bitte WhatsApp-Archiv erneut mit install_app.sh installieren."))
                }

                let extractionReport = try await Self.runPython(
                    pythonURL,
                    scriptURL: extractorURL,
                    arguments: [backupURL.path, ArchiveStorageLocation.rootURL.path],
                    progress: { [self] status in
                        updateBackupImportProgress(status, phase: 0.0, weight: 0.70)
                    }
                )
                backupImportProgress = 0.70
                backupImportStatus = ArchiveText.localized("Chats und Kontaktnamen werden ins Archiv übernommen …")
                let accountSources = Self.accountSources(from: extractionReport)
                guard !accountSources.isEmpty else {
                    throw BackupImportError(ArchiveText.localized("Im Backup wurden keine lesbaren WhatsApp-Kontodaten gefunden."))
                }
                var importReports: [String] = []
                for (index, source) in accountSources.enumerated() {
                    let accountPhase = Double(index) / Double(accountSources.count)
                    backupImportStatus = ArchiveText.format("%@ wird ins Archiv übernommen …", source.name)
                    let importReport = try await Self.runPython(
                        pythonURL,
                        scriptURL: importerURL,
                        arguments: [source.database.path, archiveURL.path, source.contacts?.path ?? "-", source.id, source.name]
                    ) { [self] status in
                        updateBackupImportProgress(status, phase: 0.70 + 0.29 * accountPhase, weight: 0.29 / Double(accountSources.count))
                    }
                    importReports.append(importReport)
                }
                backupImportProgress = 0.99
                backupImportStatus = ArchiveText.localized("Chatliste wird aktualisiert …")
                let refreshedSourceChats = try await refreshChats()
                sourceChats = refreshedSourceChats
                let refreshedChats = withAccountNames(Self.applying(savedMerges.merges, to: refreshedSourceChats))
                chats = refreshedChats
                applySavedDefaultAccount()
                if let selectedChat, let refreshed = refreshedChats.first(where: { $0.id == selectedChat.id }) {
                    select(refreshed)
                } else if selectedChat != nil {
                    selectedChat = nil
                    messages = []
                }
                errorMessage = nil
                backupImportProgress = 1
                let summaries = importReports.map(Self.localizedImportReport).joined(separator: "\n\n")
                backupImportResult = ArchiveText.format("Backup erfolgreich eingelesen.\n\n%@\n\n%@", summaries, Self.relevantMediaReport(from: extractionReport))
            } catch {
                backupImportResult = ArchiveText.format("Backup konnte nicht vollständig eingelesen werden.\n\n%@\n\nDu kannst denselben Import erneut starten. Bereits übernommene Nachrichten werden anhand ihrer stabilen IDs abgeglichen; dadurch entstehen beim Fortsetzen keine Duplikate.", error.localizedDescription)
            }
            isImportingBackup = false
            backupImportStatus = ""
            backupImportProgress = 0
            showBackupImportResult = true
        }
    }

    private func updateBackupImportProgress(_ status: String, phase: Double, weight: Double) {
        let parts = status.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let percent = Double(parts[0]) else {
            backupImportStatus = status
            return
        }
        let localProgress = min(max(percent / 100, 0), 1)
        backupImportProgress = min(max(phase + weight * localProgress, 0), 0.99)
        backupImportStatus = ArchiveText.progress(String(parts[1]))
    }

    private static func relevantMediaReport(from report: String) -> String {
        guard let line = report.split(separator: "\n").map(String.init).first(where: { $0.hasPrefix("Medienanhänge:") }) else {
            return ArchiveText.localized("Der Medienstatus wurde vom Extraktor nicht ausgegeben.")
        }
        let regex = try? NSRegularExpression(pattern: #"[0-9][0-9,.]*"#)
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        let counts = regex?.matches(in: line, range: range).compactMap { Range($0.range, in: line).map { String(line[$0]) } } ?? []
        guard counts.count == 3 else {
            return ArchiveText.localized("Medienanhänge:") + " " + String(line.dropFirst("Medienanhänge:".count))
        }
        return ArchiveText.format(
            "Medienanhänge: %@ neu kopiert, %@ bereits aktuell, %@ im Backup nicht verfügbar oder nicht lesbar.",
            counts[0], counts[1], counts[2]
        )
    }

    private static func localizedImportReport(_ report: String) -> String {
        report.split(separator: "\n").map(String.init).map { line in
            if line.hasPrefix("Chats:") {
                let expression = try? NSRegularExpression(pattern: #"[0-9][0-9,.]*"#)
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                let values = expression?.matches(in: line, range: range).compactMap {
                    Range($0.range, in: line).map { String(line[$0]) }
                } ?? []
                if values.count == 3 {
                    return ArchiveText.format(
                        "Chats: %@; Nachrichten verarbeitet: %@; Medienverweise: %@",
                        values[0], values[1], values[2]
                    )
                }
            }
            if line.hasPrefix("Archiv: ") {
                return ArchiveText.format("Archiv: %@", String(line.dropFirst("Archiv: ".count)))
            }
            return ArchiveText.localized(line)
        }
        .joined(separator: "\n")
    }

    private struct ExtractedAccountSource {
        let id: String
        let name: String
        let database: URL
        let contacts: URL?
    }

    private static func accountSources(from report: String) -> [ExtractedAccountSource] {
        report.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, fields[0] == "ACCOUNT_SOURCE" else { return nil }
            return ExtractedAccountSource(
                id: fields[1],
                name: ArchiveText.accountName(fields[2]),
                database: URL(fileURLWithPath: fields[3]),
                contacts: fields[4] == "-" ? nil : URL(fileURLWithPath: fields[4])
            )
        }
    }

    func createArchiveBackup(at destination: URL, password: String) {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhatsAppArchive-\(UUID().uuidString).zip")
        runArchiveOperation(
            script: "backup_archive.py",
            arguments: [temporaryURL.path, ArchiveStorageLocation.rootURL.path],
            password: password,
            success: ArchiveText.localized("Archiv einschließlich Medien und Chat-Zusammenführungen wurde gesichert."),
            copyResultTo: destination,
            removeTemporaryResult: temporaryURL
        )
    }

    func requestArchiveRestore(from source: URL) {
        pendingRestoreURL = source
        showRestoreConfirmation = true
    }

    func restoreArchiveBackup(password: String) {
        guard let source = pendingRestoreURL else { return }
        pendingRestoreURL = nil
        runArchiveOperation(script: "restore_archive.py", arguments: [source.path, ArchiveStorageLocation.rootURL.path], password: password, success: ArchiveText.localized("Archiv wurde wiederhergestellt."))
    }

    private func runArchiveOperation(
        script: String,
        arguments: [String],
        password: String,
        success: String,
        copyResultTo destination: URL? = nil,
        removeTemporaryResult temporaryURL: URL? = nil
    ) {
        guard !isImportingBackup else { return }
        isImportingBackup = true
        isPerformingArchiveOperation = true
        archiveOperationProgress = 0
        backupImportStatus = ArchiveText.localized(script == "backup_archive.py" ? "Archiv wird gesichert …" : "Archiv wird wiederhergestellt …")
        Task {
            do {
                let supportRoot = Self.helperRoot
                let pythonURL = supportRoot.appendingPathComponent(".venv/bin/python")
                let scriptURL = supportRoot.appendingPathComponent(script)
                guard FileManager.default.isExecutableFile(atPath: pythonURL.path), FileManager.default.fileExists(atPath: scriptURL.path) else {
                    throw BackupImportError(ArchiveText.localized("Python-Umgebung oder Archivskript fehlt. Bitte WhatsApp-Archiv erneut mit install_app.sh installieren."))
                }
                _ = try await Self.runPython(
                    pythonURL,
                    scriptURL: scriptURL,
                    arguments: arguments,
                    inputData: Data((password + "\n").utf8),
                    progress: { [self] status in
                        let parts = status.split(separator: ":", maxSplits: 1)
                        if parts.count == 2, let percent = Double(parts[0]) {
                            archiveOperationProgress = min(max(percent / 100, 0), 1)
                            backupImportStatus = ArchiveText.progress(String(parts[1]))
                        } else {
                            backupImportStatus = ArchiveText.progress(status)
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
                archiveOperationMessage = ArchiveText.format("Archivvorgang fehlgeschlagen.\n\n%@", error.localizedDescription)
            }
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
            isImportingBackup = false
            isPerformingArchiveOperation = false
            backupImportStatus = ""
            showArchiveOperationResult = true
        }
    }

    private static var helperRoot: URL {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WhatsAppArchive", isDirectory: true)
        if FileManager.default.fileExists(atPath: support.appendingPathComponent(".venv/bin/python").path) {
            return support
        }
        // Development fallback while running the app directly from the repository.
        return Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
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
        inputData: Data? = nil,
        progress: ((String) -> Void)? = nil
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                let input = Pipe()
                process.executableURL = pythonURL
                process.arguments = ["-u", scriptURL.path] + arguments
                process.standardOutput = output
                process.standardError = output
                process.standardInput = input
                do {
                    try process.run()
                    if let inputData { input.fileHandleForWriting.write(inputData) }
                    try? input.fileHandleForWriting.close()
                    try? output.fileHandleForWriting.close()
                    var data = Data()
                    var lineBuffer = Data()
                    let reader = output.fileHandleForReading
                    while true {
                        let chunk = reader.readData(ofLength: 8_192)
                        guard !chunk.isEmpty else { break }
                        lineBuffer.append(chunk)
                        while let newline = lineBuffer.range(of: Data([0x0A])) {
                            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<newline.lowerBound)
                            lineBuffer.removeSubrange(lineBuffer.startIndex..<newline.upperBound)
                            if let line = String(data: lineData, encoding: .utf8), line.hasPrefix("PROGRESS:") {
                                let status = String(line.dropFirst("PROGRESS:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                                DispatchQueue.main.async { progress?(status) }
                            } else {
                                data.append(lineData)
                                data.append(0x0A)
                            }
                        }
                    }
                    if let line = String(data: lineBuffer, encoding: .utf8), line.hasPrefix("PROGRESS:") {
                        let status = String(line.dropFirst("PROGRESS:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        DispatchQueue.main.async { progress?(status) }
                    } else {
                        data.append(lineBuffer)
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
                    self.searchResults = results.map { result in
                        let displayTitle = self.chats.first(where: { $0.sourceChatIDs.contains(result.chatID) })?.title ?? result.chatTitle
                        return MessageSearchResult(
                            id: result.id,
                            chatID: result.chatID,
                            chatTitle: displayTitle,
                            sentAt: result.sentAt,
                            snippet: result.snippet
                        )
                    }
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
            errorMessage = ArchiveText.format("Chat-Zusammenführung konnte nicht gespeichert werden: %@", error.localizedDescription)
            return
        }
        chats = withAccountNames(Self.applying(savedMerges.merges, to: sourceChats))
        showMergeSheet = false
        if let mergedChat = chats.first(where: { $0.id == merge.id }) { select(mergedChat) }
    }

    func unmergeChat(_ chat: ChatSummary) {
        guard chat.sourceChatIDs.count > 1 else { return }
        savedMerges.merges.removeAll { $0.id == chat.id }
        do {
            try writeSavedMerges()
        } catch {
            errorMessage = ArchiveText.format("Zusammenführung konnte nicht aufgehoben werden: %@", error.localizedDescription)
            return
        }
        chats = withAccountNames(Self.applying(savedMerges.merges, to: sourceChats))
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

    func hasCustomDisplayName(_ chat: ChatSummary) -> Bool {
        savedChatNames.names[chat.id] != nil
    }

    func setChatDisplayName(_ chat: ChatSummary, name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var updatedNames = savedChatNames
        if trimmed.isEmpty {
            updatedNames.names.removeValue(forKey: chat.id)
        } else {
            updatedNames.names[chat.id] = trimmed
        }
        do {
            let directory = chatNamesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(updatedNames).write(to: chatNamesURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: chatNamesURL.path)
            savedChatNames = updatedNames
            chats = withAccountNames(Self.applying(savedMerges.merges, to: sourceChats))
            if let selectedChat, let refreshed = chats.first(where: { $0.id == selectedChat.id }) {
                self.selectedChat = refreshed
            }
            searchResults = searchResults.map { result in
                let displayTitle = chats.first(where: { $0.sourceChatIDs.contains(result.chatID) })?.title ?? result.chatTitle
                return MessageSearchResult(
                    id: result.id,
                    chatID: result.chatID,
                    chatTitle: displayTitle,
                    sentAt: result.sentAt,
                    snippet: result.snippet
                )
            }
        } catch {
            errorMessage = ArchiveText.format("Chatname konnte nicht gespeichert werden: %@", error.localizedDescription)
        }
    }

    private var chatNamesURL: URL {
        archiveURL.deletingLastPathComponent().appendingPathComponent("chat-names.json")
    }

    private func readChatNames() -> SavedChatNames {
        guard let data = try? Data(contentsOf: chatNamesURL) else { return SavedChatNames() }
        return (try? JSONDecoder().decode(SavedChatNames.self, from: data)) ?? SavedChatNames()
    }

    func beginEditingAccountNames() {
        accountNamesSaveMessage = nil
        accountNameDraft = Dictionary(uniqueKeysWithValues: accountChoices.map { ($0.id, $0.name) })
        if !accountChoices.contains(where: { $0.id == defaultAccountID }) {
            defaultAccountID = accountChoices.first(where: { $0.id == "primary" })?.id ?? accountChoices.first?.id ?? "primary"
        }
    }

    func setAccountNameDraft(_ name: String, for accountID: String) {
        accountNameDraft[accountID] = name
        accountNamesSaveMessage = nil
    }

    func saveAccountNames() {
        var names: [String: String] = [:]
        for account in accountChoices {
            let edited = (accountNameDraft[account.id] ?? account.name).trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceName = sourceChats.first(where: { $0.accountID == account.id })?.accountName ?? account.name
            let defaultName = ArchiveText.accountName(sourceName)
            if !edited.isEmpty, edited != defaultName {
                names[account.id] = edited
            }
        }
        var updatedNames = savedAccountNames
        updatedNames.names = names
        updatedNames.defaultAccountID = defaultAccountID
        do {
            let directory = accountNamesURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(updatedNames).write(to: accountNamesURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: accountNamesURL.path)
            savedAccountNames = updatedNames
            chats = withAccountNames(Self.applying(savedMerges.merges, to: sourceChats))
            applySavedDefaultAccount()
            if let selectedChat, let refreshed = chats.first(where: { $0.id == selectedChat.id }) {
                self.selectedChat = refreshed
            }
            if let selectedChat, selectedChat.accountID != "merged", selectedChat.accountID != selectedAccountID {
                self.selectedChat = nil
                messages = []
            }
            accountNamesSaveMessage = ArchiveText.localized("Kontonamen wurden gespeichert.")
        } catch {
            accountNamesSaveMessage = ArchiveText.format("Kontonamen konnten nicht gespeichert werden: %@", error.localizedDescription)
        }
    }

    private var accountNamesURL: URL {
        archiveURL.deletingLastPathComponent().appendingPathComponent("account-names.json")
    }

    private func readAccountNames() -> SavedAccountNames {
        guard let data = try? Data(contentsOf: accountNamesURL) else { return SavedAccountNames() }
        return (try? JSONDecoder().decode(SavedAccountNames.self, from: data)) ?? SavedAccountNames()
    }

    private func applySavedDefaultAccount() {
        let available = Set(accountChoices.map(\.id))
        let storedDefault = savedAccountNames.defaultAccountID
        let resolved = storedDefault.flatMap { available.contains($0) ? $0 : nil }
            ?? (available.contains("primary") ? "primary" : accountChoices.first?.id)
        if let resolved {
            defaultAccountID = resolved
            selectedAccountID = resolved
        }
    }

    private func withAccountNames(_ chats: [ChatSummary]) -> [ChatSummary] {
        chats.map { chat in
            let title = savedChatNames.names[chat.id] ?? chat.title
            let accountName = chat.accountID == "merged"
                ? ArchiveText.accountName(chat.accountName)
                : ArchiveText.accountName(savedAccountNames.names[chat.accountID].flatMap { $0.isEmpty ? nil : $0 } ?? chat.accountName)
            guard title != chat.title || accountName != chat.accountName else { return chat }
            return ChatSummary(
                id: chat.id, title: title, jid: chat.jid, accountID: chat.accountID,
                accountName: accountName, sessionType: chat.sessionType, messageCount: chat.messageCount,
                latestMessageAt: chat.latestMessageAt, sourceChatIDs: chat.sourceChatIDs
            )
        }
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
                accountID: Set(members.map(\.accountID)).count == 1 ? members.first?.accountID ?? "primary" : "merged",
                accountName: Set(members.map(\.accountName)).count == 1
                    ? members.first?.accountName ?? ArchiveText.localized("Hauptkonto")
                    : ArchiveText.localized("Kontenübergreifend"),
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
