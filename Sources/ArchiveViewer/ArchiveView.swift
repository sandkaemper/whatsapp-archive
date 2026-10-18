import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct ArchiveView: View {
    @StateObject private var model = ArchiveViewModel()

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
        } detail: {
            detail
        }
        .task { model.loadChats() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("WhatsApp-Archiv \(WhatsAppArchiveApp.version)")
                    .font(.headline)
            }
        }
        .alert("Backup einlesen", isPresented: $model.showBackupImportResult) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.backupImportResult)
        }
        .alert("Archivvorgang", isPresented: $model.showArchiveOperationResult) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.archiveOperationMessage)
        }
        .alert("Archiv wiederherstellen?", isPresented: $model.showRestoreConfirmation) {
            Button("Abbrechen", role: .cancel) { }
            Button("Wiederherstellen", role: .destructive) { model.restoreArchiveBackup() }
        } message: {
            Text("Die aktuelle Archivdatenbank, Medien und Chat-Zusammenführungen werden durch den Stand der Sicherung ersetzt.")
        }
        .sheet(isPresented: $model.showMergeSheet) {
            if let selectedChat = model.selectedChat {
                MergeChatsSheet(
                    selectedChat: selectedChat,
                    candidates: model.chats.filter { $0.id != selectedChat.id }
                ) { otherChat, title in
                    model.mergeChats(selectedChat, with: otherChat, title: title)
                }
            }
        }
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = "iOS-Backup auswählen"
        panel.prompt = "Backup auswählen"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        let backupsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MobileSync/Backup", isDirectory: true)
        if FileManager.default.fileExists(atPath: backupsURL.path) {
            panel.directoryURL = backupsURL
        }
        if panel.runModal() == .OK, let url = panel.url {
            model.importBackup(at: url)
        }
    }

    private func saveArchiveBackup() {
        let panel = NSSavePanel()
        panel.title = "Archiv sichern"
        panel.nameFieldStringValue = "WhatsAppArchive-\(Date.now.formatted(.iso8601.year().month().day())).zip"
        panel.allowedContentTypes = [.zip]
        if panel.runModal() == .OK, let url = panel.url { model.createArchiveBackup(at: url) }
    }

    private func chooseArchiveRestore() {
        let panel = NSOpenPanel()
        panel.title = "Archiv-Sicherung auswählen"
        panel.allowedContentTypes = [.zip]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.requestArchiveRestore(from: url) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Chats und Nachrichten suchen", text: Binding(
                    get: { model.searchText },
                    set: { model.setSearchText($0) }
                ))
                .textFieldStyle(.plain)
                .accessibilityLabel("Chats und Nachrichten suchen")
                if !model.searchText.isEmpty {
                    Button {
                        model.setSearchText("")
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .padding(12)

            Button(action: chooseBackupFolder) {
                HStack(spacing: 8) {
                    if model.isImportingBackup {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "iphone.and.arrow.down")
                    }
                    Text(model.isImportingBackup ? model.backupImportStatus : "Backup einlesen")
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(model.isImportingBackup)
            .help("Ein neues verschlüsseltes iOS-Backup ins lokale Archiv übernehmen")
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                Button("Archiv sichern", systemImage: "archivebox") { saveArchiveBackup() }
                    .frame(maxWidth: .infinity)
                Button("Wiederherstellen", systemImage: "arrow.counterclockwise") { chooseArchiveRestore() }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.isImportingBackup)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            if model.isPerformingArchiveOperation {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.backupImportStatus).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(Int(model.archiveOperationProgress * 100)) %")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    ProgressView(value: model.archiveOperationProgress)
                        .tint(.green)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            if model.isImportingBackup && !model.isPerformingArchiveOperation {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.backupImportStatus).font(.caption).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            if model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
                searchResults
            } else {
                chatList
            }
        }
        .background(.regularMaterial)
    }

    private var chatList: some View {
        List(selection: Binding(
            get: { model.selectedChat?.id },
            set: { id in
                if let id, let chat = model.chats.first(where: { $0.id == id }) { model.select(chat) }
            }
        )) {
            ForEach(model.chats) { chat in
                ChatRow(chat: chat)
                    .tag(chat.id)
                    .contentShape(Rectangle())
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.isLoadingChats {
                ProgressView("Chats werden geladen …")
            } else if model.chats.isEmpty && model.errorMessage != nil {
                ContentUnavailableView("Archiv nicht verfügbar", systemImage: "externaldrive.badge.exclamationmark", description: Text(model.errorMessage ?? ""))
                    .padding()
            } else if model.chats.isEmpty {
                ContentUnavailableView("Keine Chats gefunden", systemImage: "bubble.left", description: Text("Das Archiv enthält noch keine Chats."))
                    .padding()
            }
        }
    }

    private var searchResults: some View {
        List(model.searchResults) { result in
            Button {
                guard let chat = model.chats.first(where: { $0.sourceChatIDs.contains(result.chatID) }) else { return }
                model.select(chat, around: result.id, date: result.sentAt)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(result.chatTitle).font(.headline).lineLimit(1)
                        Spacer(minLength: 4)
                        if let sentAt = result.sentAt { Text(sentAt, style: .date).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(result.snippet.isEmpty ? "Nachricht ohne Text" : result.snippet)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .overlay {
            if model.searchResults.isEmpty {
                ContentUnavailableView("Keine Treffer", systemImage: "text.magnifyingglass", description: Text("Mindestens zwei Zeichen eingeben."))
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let chat = model.selectedChat {
            ConversationView(chat: chat, model: model)
        } else if let error = model.errorMessage {
            ContentUnavailableView("Archiv nicht verfügbar", systemImage: "externaldrive.badge.exclamationmark", description: Text(error))
                .padding(30)
        } else {
            ContentUnavailableView("Chat auswählen", systemImage: "bubble.left.and.bubble.right", description: Text("Wähle links einen Chat oder suche nach einer Nachricht."))
        }
    }
}

private struct ChatRow: View {
    let chat: ChatSummary

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.green.opacity(0.15)).frame(width: 42, height: 42)
                Image(systemName: chat.sessionType == 1 ? "person.2.fill" : "person.fill")
                    .foregroundStyle(Color.green)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(chat.title).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = chat.latestMessageAt {
                        Text(date, style: .date).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text("\(chat.messageCount.formatted()) Nachrichten")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if chat.sourceChatIDs.count > 1 {
                    Text("\(chat.sourceChatIDs.count) Chats zusammengeführt")
                        .font(.caption2).foregroundStyle(.green).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ConversationView: View {
    let chat: ChatSummary
    @ObservedObject var model: ArchiveViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 34)).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.title).font(.title3.weight(.semibold))
                    HStack(spacing: 7) {
                        Text("\(chat.messageCount.formatted()) Nachrichten")
                            .font(.caption).foregroundStyle(.secondary)
                        if chat.sourceChatIDs.count > 1 {
                            Text("· \(chat.sourceChatIDs.count) Chats zusammengeführt")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                }
                Spacer()
                Text("Nur lokale Archivansicht")
                    .font(.caption).foregroundStyle(.secondary)
                Menu {
                    Button("Chats zusammenführen", systemImage: "arrow.triangle.merge") {
                        model.showMergeSheet = true
                    }
                    if chat.sourceChatIDs.count > 1 {
                        Button("Zusammenführung aufheben", systemImage: "arrow.uturn.backward", role: .destructive) {
                            model.unmergeChat(chat)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .help("Chat-Aktionen")
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()

            HStack(spacing: 12) {
                Text("Zeitraum")
                    .font(.caption.weight(.medium))
                DatePicker("Von", selection: $model.dateFilterStart, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .fixedSize()
                DatePicker("Bis", selection: $model.dateFilterEnd, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .fixedSize()
                Button("Anwenden", action: model.applyDateFilter)
                    .disabled(model.dateFilterStart > model.dateFilterEnd)
                if model.isDateFilterActive {
                    Button("Zurücksetzen", action: model.clearDateFilter)
                    Text("Filter aktiv")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                } else {
                    Text("Noch nicht angewendet")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            Divider()

            if model.isLoading && model.messages.isEmpty {
                ProgressView("Nachrichten werden geladen …").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.isDateFilterActive && model.messages.isEmpty {
                ContentUnavailableView("Keine Nachrichten in diesem Zeitraum", systemImage: "calendar.badge.exclamationmark", description: Text("Passe das Start- oder Enddatum an oder setze den Filter zurück."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 9) {
                            Button("Ältere Nachrichten laden") { model.loadOlderMessages() }
                                .buttonStyle(.bordered).padding(.vertical, 8)
                            ForEach(model.messages) { message in
                                MessageBubble(message: message, chatTitle: chat.title,
                                              isGroupChat: chat.sessionType == 1 || chat.sessionType == 5,
                                              highlighted: message.id == model.highlightedMessageID,
                                              onOpenAttachment: { NSWorkspace.shared.open($0) })
                                    .id(message.id)
                            }
                        }
                        .padding(.horizontal, 24).padding(.vertical, 18)
                    }
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.75))
                    .onChange(of: model.messages.count) { _, _ in
                        if let highlighted = model.highlightedMessageID,
                           model.messages.contains(where: { $0.id == highlighted }) {
                            proxy.scrollTo(highlighted, anchor: .center)
                        } else if let last = model.messages.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .onAppear {
                        if let highlighted = model.highlightedMessageID {
                            proxy.scrollTo(highlighted, anchor: .center)
                        } else if let last = model.messages.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .onChange(of: chat.id) { _, _ in
            if model.selectedChat?.id != chat.id { model.select(chat) }
        }
    }
}

private struct MergeChatsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let selectedChat: ChatSummary
    let candidates: [ChatSummary]
    let onMerge: (ChatSummary, String) -> Void

    @StateObject private var form: MergeChatsForm

    init(selectedChat: ChatSummary, candidates: [ChatSummary], onMerge: @escaping (ChatSummary, String) -> Void) {
        self.selectedChat = selectedChat
        self.candidates = candidates
        self.onMerge = onMerge
        _form = StateObject(wrappedValue: MergeChatsForm())
    }

    private var filteredCandidates: [ChatSummary] {
        let query = form.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return candidates }
        return candidates.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var selectedOtherChat: ChatSummary? {
        guard let id = form.selectedChatID else { return nil }
        return candidates.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chats zusammenführen")
                .font(.title2.weight(.semibold))
            Text("Wähle den weiteren Chat und den Namen, der für den gemeinsamen Verlauf angezeigt werden soll. Die Zuordnung bleibt bei weiteren Backup-Importen erhalten.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Chat suchen", text: $form.searchText)
                .textFieldStyle(.roundedBorder)
            List(filteredCandidates, selection: $form.selectedChatID) { chat in
                ChatRow(chat: chat)
                    .tag(chat.id)
            }
            if let other = selectedOtherChat {
                Picker("Anzeigename", selection: $form.titleChoice) {
                    Text(selectedChat.title).tag(MergeTitleChoice.first)
                    if other.title != selectedChat.title {
                        Text(other.title).tag(MergeTitleChoice.second)
                    }
                    Text("Eigener Name …").tag(MergeTitleChoice.custom)
                }
                if form.titleChoice == .custom {
                    TextField("Eigener Anzeigename", text: $form.customTitle)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Button("Abbrechen") { dismiss() }
                Spacer()
                Button("Zusammenführen") {
                    guard let other = selectedOtherChat else { return }
                    onMerge(other, form.displayTitle(firstTitle: selectedChat.title, secondTitle: other.title))
                }
                .buttonStyle(.borderedProminent)
                .disabled(form.selectedChatID == nil || !form.hasValidTitle)
            }
        }
        .padding(20)
        .frame(minWidth: 500, minHeight: 560)
        .onChange(of: form.selectedChatID) { _, id in
            guard let id, let other = candidates.first(where: { $0.id == id }) else { return }
            form.suggestTitle(firstTitle: selectedChat.title, secondTitle: other.title)
        }
    }
}

private enum MergeTitleChoice: Hashable {
    case first
    case second
    case custom
}

@MainActor
private final class MergeChatsForm: ObservableObject {
    @Published var searchText = ""
    @Published var selectedChatID: String?
    @Published var titleChoice: MergeTitleChoice = .first
    @Published var customTitle = ""

    var hasValidTitle: Bool {
        titleChoice != .custom || !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func displayTitle(firstTitle: String, secondTitle: String) -> String {
        switch titleChoice {
        case .first: firstTitle
        case .second: secondTitle
        case .custom: customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func suggestTitle(firstTitle: String, secondTitle: String) {
        let firstLooksLikeNumber = firstTitle.filter(\.isNumber).count >= 7 && !firstTitle.contains(where: \.isLetter)
        let secondLooksLikeNumber = secondTitle.filter(\.isNumber).count >= 7 && !secondTitle.contains(where: \.isLetter)
        if firstLooksLikeNumber && !secondLooksLikeNumber {
            titleChoice = .second
        } else {
            titleChoice = .first
        }
    }
}

private struct MessageBubble: View {
    let message: ArchivedMessage
    let chatTitle: String
    let isGroupChat: Bool
    let highlighted: Bool
    let onOpenAttachment: (URL) -> Void

    private var alignment: HorizontalAlignment { message.isFromMe ? .trailing : .leading }
    private var bubbleColor: Color { message.isFromMe ? Color.green.opacity(0.17) : Color(nsColor: .controlBackgroundColor) }

    var body: some View {
        HStack {
            if message.isFromMe { Spacer(minLength: 90) }
            VStack(alignment: alignment, spacing: 5) {
                if !message.isFromMe && isGroupChat {
                    if let sender = message.senderName, sender != chatTitle {
                        Text(sender).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if let text = message.text, !text.isEmpty {
                    Text(text)
                        .font(.body).textSelection(.enabled).frame(maxWidth: 620, alignment: .leading)
                } else if message.media.isEmpty {
                    Text(fallbackText)
                        .font(.body).textSelection(.enabled).frame(maxWidth: 620, alignment: .leading)
                }
                ForEach(message.media) { attachment in
                    let fileURL = attachment.fileURL
                    let isAvailable = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                    if isAvailable, let fileURL, attachment.isImage {
                        ImageAttachmentPreview(url: fileURL, onOpen: onOpenAttachment)
                    } else {
                        Button {
                            if isAvailable, let fileURL { onOpenAttachment(fileURL) }
                        } label: {
                            Label(
                                isAvailable ? attachment.displayName : "\(attachment.displayName) (nicht im Backup)",
                                systemImage: isAvailable ? attachment.systemImage : "exclamationmark.triangle"
                            )
                            .font(.caption)
                            .lineLimit(1)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!isAvailable)
                        .help(isAvailable ? "Anhang in der Vorschau öffnen" : "Diese Datei ist im ausgewählten Backup nicht vorhanden")
                    }
                }
                HStack(spacing: 6) {
                    if !message.media.isEmpty {
                        Label("\(message.media.count) \(message.media.count == 1 ? "Anhang" : "Anhänge")", systemImage: "paperclip")
                    }
                    if let date = message.sentAt {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(bubbleColor, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 13).stroke(Color.accentColor, lineWidth: 2)
                }
            }
            if !message.isFromMe { Spacer(minLength: 90) }
        }
    }

    private var fallbackText: String {
        if message.messageType == 10 { return isGroupChat ? "Gruppenereignis" : "WhatsApp-Anruf" }
        if let type = message.messageType { return "Nachricht oder Ereignis (Typ \(type))" }
        return "Nachricht ohne Text"
    }
}

private struct ImageAttachmentPreview: View {
    let url: URL
    let onOpen: (URL) -> Void

    @StateObject private var thumbnailModel = ImageThumbnailModel()

    var body: some View {
        Button { onOpen(url) } label: {
            Group {
                if let thumbnail = thumbnailModel.image {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: 320, maxHeight: 240)
            .background(Color.black.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .bottomLeading) {
                Text(url.lastPathComponent)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.white)
                    .padding(6)
            }
        }
        .buttonStyle(.plain)
        .help("Bild in der Vorschau öffnen")
        .task(id: url) { await thumbnailModel.load(url: url) }
    }
}

@MainActor
private final class ImageThumbnailModel: ObservableObject {
    @Published private(set) var image: NSImage?

    func load(url: URL) async {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 640, height: 480),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            image = representation.nsImage
        } catch {
            image = NSImage(contentsOf: url)
        }
    }
}
