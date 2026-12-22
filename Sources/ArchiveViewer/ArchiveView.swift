import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct ArchiveView: View {
    @StateObject private var model = ArchiveViewModel()
    @State private var chatToRename: ChatSummary?
    @State private var chatNameDraft = ""
    @State private var showRenameChat = false
    @AppStorage("preferredLanguage") private var preferredLanguage = "automatic"
    @AppStorage(UpdateController.automaticCheckKey) private var checksForUpdates = true

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
        } detail: {
            detail
        }
        .environment(\.locale, ArchiveText.locale)
        .task { model.loadChats() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("WhatsApp-Archiv \(WhatsAppArchiveApp.version)")
                    .font(.headline)
            }
        }
        .alert("Anzeigenamen ändern", isPresented: $showRenameChat) {
            TextField("Anzeigename", text: $chatNameDraft)
            Button("Abbrechen", role: .cancel) { chatToRename = nil }
            Button("Sichern") {
                if let chatToRename {
                    model.setChatDisplayName(chatToRename, name: chatNameDraft)
                }
                chatToRename = nil
            }
        } message: {
            Text("Der Name wird lokal gespeichert und bleibt bei späteren Backup-Importen erhalten.")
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
            Button("Weiter", role: .destructive) {
                if let password = requestArchivePassword(confirm: false) {
                    model.restoreArchiveBackup(password: password)
                }
            }
        } message: {
            Text("Die aktuelle Archivdatenbank, Medien, Chat-Zusammenführungen und eigene Chatnamen werden durch den Stand der Sicherung ersetzt.")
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
        .sheet(isPresented: $model.showSettings) {
            settingsSheet
        }
    }

    private func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = ArchiveText.localized("iOS-Backup auswählen")
        panel.prompt = ArchiveText.localized("Backup auswählen")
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
        panel.title = ArchiveText.localized("Archiv sichern")
        panel.nameFieldStringValue = "WhatsAppArchive-\(Date.now.formatted(.iso8601.year().month().day())).zip"
        panel.allowedContentTypes = [.zip]
        if panel.runModal() == .OK, let url = panel.url,
           let password = requestArchivePassword(confirm: true) {
            model.createArchiveBackup(at: url, password: password)
        }
    }

    private func chooseArchiveRestore() {
        let panel = NSOpenPanel()
        panel.title = ArchiveText.localized("Archiv-Sicherung auswählen")
        panel.allowedContentTypes = [.zip]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.requestArchiveRestore(from: url) }
    }

    private func chooseArchiveStorageFolder() {
        let panel = NSOpenPanel()
        panel.title = ArchiveText.localized("Lokalen Archivordner auswählen")
        panel.prompt = ArchiveText.localized("Diesen Ordner verwenden")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: model.archiveStoragePath, isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            model.changeArchiveStorageLocation(to: url)
        }
    }

    private func requestArchivePassword(confirm: Bool) -> String? {
        let fieldWidth: CGFloat = 360
        let fieldHeight: CGFloat = 28
        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: confirm ? 34 : 0, width: fieldWidth, height: fieldHeight))
        passwordField.placeholderString = ArchiveText.localized("Mindestens 8 Zeichen")
        let fields = [passwordField]
        var confirmationField: NSSecureTextField?
        if confirm {
            let second = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: fieldHeight))
            second.placeholderString = ArchiveText.localized("Passwort wiederholen")
            confirmationField = second
        }
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: confirm ? 62 : fieldHeight))
        for field in fields + (confirmationField.map { [$0] } ?? []) {
            field.isBezeled = true
            field.isBordered = true
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            accessory.addSubview(field)
        }
        let alert = NSAlert()
        alert.messageText = ArchiveText.localized(confirm ? "Sicherungs-Passwort festlegen" : "Sicherungs-Passwort eingeben")
        alert.informativeText = confirm
            ? ArchiveText.localized("Die ZIP-Sicherung wird mit AES-256 verschlüsselt. Das Passwort wird nicht gespeichert.")
            : ArchiveText.localized("Gib das Passwort ein, mit dem diese ZIP-Sicherung erstellt wurde.")
        alert.accessoryView = accessory
        alert.addButton(withTitle: ArchiveText.localized(confirm ? "Sichern" : "Entschlüsseln"))
        alert.addButton(withTitle: ArchiveText.localized("Abbrechen"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let password = passwordField.stringValue
        guard password.count >= 8,
              !password.contains("\n"), !password.contains("\r") else {
            showPasswordNotice(ArchiveText.localized("Das Passwort muss mindestens 8 Zeichen enthalten und darf keinen Zeilenumbruch enthalten."))
            return nil
        }
        if let confirmationField, confirmationField.stringValue != password {
            showPasswordNotice(ArchiveText.localized("Die Passwörter stimmen nicht überein."))
            return nil
        }
        return password
    }

    private func showPasswordNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = ArchiveText.localized("Passwort nicht akzeptiert")
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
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

            if model.accountChoices.count > 1 {
                Picker("WhatsApp-Konto", selection: $model.selectedAccountID) {
                    ForEach(model.accountChoices, id: \.id) { account in
                        Text(account.name).tag(account.id)
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            Button {
                model.beginEditingAccountNames()
                model.showSettings = true
            } label: {
                Label("Einstellungen", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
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
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(model.backupImportStatus).font(.caption).lineLimit(2)
                        Spacer(minLength: 8)
                        Text("\(Int(model.backupImportProgress * 100)) %")
                            .font(.caption.monospacedDigit())
                    }
                    ProgressView(value: model.backupImportProgress)
                        .tint(.green)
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

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section(ArchiveText.localized("Sprache")) {
                    Picker(ArchiveText.localized("App-Sprache"), selection: $preferredLanguage) {
                        Text(ArchiveText.localized("Automatisch")).tag("automatic")
                        Text(ArchiveText.localized("Deutsch")).tag("de")
                        Text("English").tag("en")
                    }
                    Text(ArchiveText.localized("Bei automatischer Auswahl folgt die App der Mac-Sprache. Für nicht unterstützte Sprachen wird Englisch verwendet."))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section(ArchiveText.localized("Updates")) {
                    Toggle(ArchiveText.localized("Beim Start nach Updates suchen"), isOn: $checksForUpdates)
                    Button(ArchiveText.localized("Nach Updates suchen …"), systemImage: "arrow.down.circle") {
                        closeSettingsThen { UpdateController.shared.check(userInitiated: true) }
                    }
                    Text(ArchiveText.localized("Dabei wird nur die neueste Versionsnummer bei GitHub abgefragt. Installiert wird erst nach deiner Zustimmung."))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section(ArchiveText.localized("Backup und Archiv")) {
                    Button(action: { closeSettingsThen(chooseBackupFolder) }) {
                        Label(model.isImportingBackup ? model.backupImportStatus : ArchiveText.localized("Backup einlesen"), systemImage: "iphone.and.arrow.down")
                    }
                    .disabled(model.isImportingBackup)
                    .help("Ein neues iOS-Backup ins lokale Archiv übernehmen")

                    Button(ArchiveText.localized("Archiv sichern"), systemImage: "archivebox") {
                        closeSettingsThen(saveArchiveBackup)
                    }
                        .disabled(model.isImportingBackup)
                    Button(ArchiveText.localized("Wiederherstellen"), systemImage: "arrow.counterclockwise") {
                        closeSettingsThen(chooseArchiveRestore)
                    }
                        .disabled(model.isImportingBackup)

                    if model.isPerformingArchiveOperation || (model.isImportingBackup && !model.isPerformingArchiveOperation) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.backupImportStatus).font(.caption).foregroundStyle(.secondary)
                            if model.isPerformingArchiveOperation {
                                ProgressView(value: model.archiveOperationProgress)
                                Text("\(Int(model.archiveOperationProgress * 100)) %")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            } else {
                                ProgressView(value: model.backupImportProgress)
                                Text("\(Int(model.backupImportProgress * 100)) %")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(ArchiveText.localized("Lokaler Speicherort")) {
                    Text(model.archiveStoragePath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                    Button(ArchiveText.localized("Archivordner ändern …"), systemImage: "folder") {
                        closeSettingsThen(chooseArchiveStorageFolder)
                    }
                    .disabled(model.isImportingBackup)
                    Text(ArchiveText.localized("Datenbank, Medien und Importdateien werden dort gespeichert. Wähle einen lokalen Ordner außerhalb von iCloud Drive. Vorhandene Archivdaten werden beim Wechsel verschoben. ZIP-Sicherungen speicherst du weiterhin manuell am gewünschten Ort."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(ArchiveText.localized("WhatsApp-Konten")) {
                    if model.accountChoices.isEmpty {
                        Text(ArchiveText.localized("Konten werden nach dem ersten Backup-Import hier angezeigt."))
                            .foregroundStyle(.secondary)
                    } else {
                        Picker(ArchiveText.localized("Standardkonto"), selection: $model.defaultAccountID) {
                            ForEach(model.accountChoices, id: \.id) { account in
                                Text(account.name).tag(account.id)
                            }
                        }
                        ForEach(model.accountChoices, id: \.id) { account in
                            TextField(ArchiveText.localized("Name für %@").replacingOccurrences(of: "%@", with: account.name), text: Binding(
                                get: { model.accountNameDraft[account.id] ?? account.name },
                                set: { model.setAccountNameDraft($0, for: account.id) }
                            ))
                            .accessibilityLabel(ArchiveText.format("Name für %@", account.name))
                        }
                        Button(ArchiveText.localized("Einstellungen speichern"), systemImage: "checkmark") {
                            model.saveAccountNames()
                        }
                        if let message = model.accountNamesSaveMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(message == ArchiveText.localized("Kontonamen wurden gespeichert.") ? .green : .red)
                        }
                    }
                    Text(ArchiveText.localized("Das Standardkonto wird beim Start und nach jedem Backup-Import angezeigt. Eigene Namen bleiben bei späteren Importen erhalten."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(ArchiveText.localized("Einstellungen"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ArchiveText.localized("Fertig")) { model.showSettings = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .environment(\.locale, ArchiveText.locale)
        .frame(width: 560, height: 650)
    }

    private func closeSettingsThen(_ action: @escaping () -> Void) {
        model.showSettings = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: action)
    }

    private var chatList: some View {
        List(selection: Binding(
            get: { model.selectedChat?.id },
            set: { id in
                if let id, let chat = model.visibleChats.first(where: { $0.id == id }) { model.select(chat) }
            }
        )) {
            ForEach(model.visibleChats) { chat in
                ChatRow(chat: chat)
                    .tag(chat.id)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Anzeigenamen ändern", systemImage: "pencil") {
                            chatToRename = chat
                            chatNameDraft = chat.title
                            showRenameChat = true
                        }
                        if model.hasCustomDisplayName(chat) {
                            Button("Originalnamen wiederherstellen", systemImage: "arrow.uturn.backward") {
                                model.setChatDisplayName(chat, name: nil)
                            }
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.isLoadingChats {
                ProgressView("Chats werden geladen …")
            } else if model.visibleChats.isEmpty && model.errorMessage != nil {
                ContentUnavailableView("Archiv nicht verfügbar", systemImage: "externaldrive.badge.exclamationmark", description: Text(model.errorMessage ?? ""))
                    .padding()
            } else if model.visibleChats.isEmpty {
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
                    Text(result.snippet.isEmpty ? ArchiveText.localized("Nachricht ohne Text") : result.snippet)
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
                Text(ArchiveText.format("%@ Nachrichten", chat.messageCount.formatted()))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if chat.sourceChatIDs.count > 1 {
                    Text(ArchiveText.format("%@ Chats zusammengeführt", String(chat.sourceChatIDs.count)))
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
                        Text(ArchiveText.format("%@ Nachrichten", chat.messageCount.formatted()))
                            .font(.caption).foregroundStyle(.secondary)
                        if chat.sourceChatIDs.count > 1 {
                            Text(ArchiveText.format("· %@ Chats zusammengeführt", String(chat.sourceChatIDs.count)))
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
                            ForEach(model.messages.filter { !$0.isProtobufOnlyContainer }) { message in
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
        .onChange(of: model.dateFilterStart) { _, newStartDate in
            model.dateFilterEnd = newStartDate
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
    private var visibleMedia: [ArchivedMedia] { message.media.filter { !$0.isProtobuf } }
    private var hasMessageContent: Bool {
        !(message.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ||
            !visibleMedia.isEmpty || message.messageType == 46
    }

    private var senderLabel: String {
        if let name = message.senderName, !isTechnicalSenderID(name) { return name }
        if let number = phoneNumber(from: message.senderJID) { return number }
        return ArchiveText.localized("Unbekannter Teilnehmer")
    }

    private func isTechnicalSenderID(_ value: String) -> Bool {
        let normalized = value.lowercased()
        return normalized.contains("@lid") || normalized.contains("@s.whatsapp.net") ||
            normalized.hasPrefix("+cg") ||
            (value.count > 40 && !value.contains(where: \.isWhitespace))
    }

    private func phoneNumber(from jid: String?) -> String? {
        guard let jid else { return nil }
        let beforeDomain = jid.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
        let value = beforeDomain.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        guard value.range(of: #"^\+?[0-9][0-9 ()-]{5,20}$"#, options: .regularExpression) != nil else { return nil }
        let digits = value.filter(\.isNumber)
        guard (7...15).contains(digits.count) else { return nil }
        return (value.hasPrefix("+") ? "+" : "") + digits
    }

    var body: some View {
        HStack {
            if message.isFromMe { Spacer(minLength: 90) }
            VStack(alignment: alignment, spacing: 5) {
                if !message.isFromMe && isGroupChat && hasMessageContent {
                    let sender = senderLabel
                    if sender != chatTitle {
                        Text(sender).font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if message.messageType == 46 {
                    pollCard
                } else {
                    if let quoted = message.quotedText?.trimmingCharacters(in: .whitespacesAndNewlines), !quoted.isEmpty {
                        quotedMessageCard(quoted)
                    }
                    if let text = message.text, !text.isEmpty {
                    Text(text)
                        .font(.body).textSelection(.enabled).frame(maxWidth: 620, alignment: .leading)
                    } else if visibleMedia.isEmpty && message.media.isEmpty {
                        Text(fallbackText)
                            .font(.body).textSelection(.enabled).frame(maxWidth: 620, alignment: .leading)
                    }
                }
                ForEach(visibleMedia) { attachment in
                    let fileURL = attachment.fileURL
                    let isAvailable = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                    if attachment.isVoiceMessage {
                        VoiceMessageCard(isAvailable: isAvailable) {
                            if isAvailable, let fileURL { onOpenAttachment(fileURL) }
                        }
                    } else if isAvailable, let fileURL, attachment.isImage {
                        ImageAttachmentPreview(url: fileURL, onOpen: onOpenAttachment)
                    } else {
                        Button {
                            if isAvailable, let fileURL { onOpenAttachment(fileURL) }
                        } label: {
                            Label(
                                isAvailable ? attachment.displayName : ArchiveText.format("%@ (nicht im Backup)", attachment.displayName),
                                systemImage: isAvailable ? attachment.systemImage : "exclamationmark.triangle"
                            )
                            .font(.caption)
                            .lineLimit(1)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!isAvailable)
                        .help(ArchiveText.localized(isAvailable ? "Anhang in der Vorschau öffnen" : "Diese Datei ist im ausgewählten Backup nicht vorhanden"))
                    }
                }
                HStack(spacing: 6) {
                    if !visibleMedia.isEmpty {
                        Label(
                            ArchiveText.format(visibleMedia.count == 1 ? "%@ Anhang" : "%@ Anhänge", String(visibleMedia.count)),
                            systemImage: "paperclip"
                        )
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
        if message.messageType == 10 { return ArchiveText.localized(isGroupChat ? "Gruppenereignis" : "Ereignis (Typ 10)") }
        if let type = message.messageType { return ArchiveText.format("Nachricht oder Ereignis (Typ %lld)", type) }
        return ArchiveText.localized("Nachricht ohne Text")
    }

    private var pollCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Umfrage", systemImage: "chart.bar.xaxis")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let poll = message.poll {
                Text(poll.question).font(.body.weight(.medium)).textSelection(.enabled)
                ForEach(Array(poll.options.enumerated()), id: \.offset) { _, option in
                    HStack(spacing: 8) {
                        Image(systemName: "circle").foregroundStyle(.secondary)
                        Text(option).textSelection(.enabled)
                    }
                    .font(.callout)
                }
            } else {
                Text("Umfrage – Details werden nicht angezeigt")
                    .font(.body).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func quotedMessageCard(_ quoted: String) -> some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(message.quotedSender ?? "Zitierte Nachricht")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor).lineLimit(1)
                Text(quoted).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .padding(.leading, 8).padding(.vertical, 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

private struct VoiceMessageCard: View {
    let isAvailable: Bool
    let onOpen: () -> Void

    private let waveformHeights: [CGFloat] = [8, 14, 10, 20, 13, 25, 17, 11, 22, 15, 27, 12, 19, 9, 24, 16, 11, 21, 14, 26, 10, 18, 12, 22]

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Image(systemName: isAvailable ? "play.fill" : "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isAvailable ? Color.green : Color.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color.green.opacity(0.13), in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text(ArchiveText.localized(isAvailable ? "Sprachnachricht" : "Sprachnachricht (nicht im Backup)"))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    HStack(spacing: 2) {
                        ForEach(Array(waveformHeights.enumerated()), id: \.offset) { _, height in
                            Capsule()
                                .fill(Color.green.opacity(isAvailable ? 0.8 : 0.35))
                                .frame(width: 3, height: height)
                        }
                        Text("  \(ArchiveText.localized(isAvailable ? "Audio öffnen" : "nicht verfügbar"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(height: 27)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(width: 290, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        .help(ArchiveText.localized(isAvailable ? "Sprachnachricht in der zugeordneten App öffnen" : "Diese Audiodatei ist nicht im Backup vorhanden"))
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
        .help(ArchiveText.localized("Bild in der Vorschau öffnen"))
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
