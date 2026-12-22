import AppKit
import SwiftUI

/// Asks the user about new versions and drives the installation.
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()
    static let automaticCheckKey = "checkForUpdatesAtLaunch"
    static let failureArgument = "--update-failed"
    private static let skippedVersionKey = "skippedUpdateVersion"

    @Published private(set) var isBusy = false
    /// Number of running imports, backups and restores; an update must not interrupt them.
    private var activeArchiveOperations = 0
    private var progressPanel: NSPanel?

    private init() {}

    func archiveOperationChanged(isRunning: Bool) {
        activeArchiveOperations = max(0, activeArchiveOperations + (isRunning ? 1 : -1))
    }

    func applicationDidLaunch() {
        if CommandLine.arguments.contains(Self.failureArgument) {
            showMessage(
                ArchiveText.localized("Update fehlgeschlagen"),
                ArchiveText.format("Die bisherige Version wurde beibehalten. Einzelheiten stehen in %@.", AppUpdateService.supportURL.appendingPathComponent("update.log").path)
            )
            return
        }
        let isEnabled = UserDefaults.standard.object(forKey: Self.automaticCheckKey) as? Bool ?? true
        guard isEnabled, AppUpdateService.isInstalledApp else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                guard let current = AppVersion(WhatsAppArchiveApp.version),
                      let release = try await AppUpdateService.latestRelease(),
                      let version = release.version, version > current else {
                    if userInitiated {
                        showMessage(
                            ArchiveText.localized("Kein Update verfügbar"),
                            ArchiveText.format("Es gibt keine neuere veröffentlichte Version als %@.", WhatsAppArchiveApp.version)
                        )
                    }
                    return
                }
                if !userInitiated, UserDefaults.standard.string(forKey: Self.skippedVersionKey) == version.description { return }
                await offer(release, version: version)
            } catch {
                // Being offline at launch is normal and must not bother the user.
                if userInitiated {
                    showMessage(ArchiveText.localized("Updateprüfung fehlgeschlagen"), error.localizedDescription)
                }
            }
        }
    }

    private func offer(_ release: AppRelease, version: AppVersion) async {
        let canInstall = AppUpdateService.canReplaceInstalledApp
        let alert = NSAlert()
        alert.messageText = ArchiveText.format("Version %@ ist verfügbar", version.description)
        var text = ArchiveText.format("Installiert ist Version %@. Dein Archiv bleibt beim Update unverändert.", WhatsAppArchiveApp.version)
        if let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            text += "\n\n" + (notes.count > 1_000 ? notes.prefix(1_000) + " …" : notes)
        }
        alert.informativeText = text
        alert.addButton(withTitle: ArchiveText.localized(canInstall ? "Installieren und neu starten" : "Downloadseite öffnen"))
        alert.addButton(withTitle: ArchiveText.localized("Später"))
        alert.addButton(withTitle: ArchiveText.localized("Diese Version überspringen"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if canInstall {
                await install(release, version: version)
            } else {
                NSWorkspace.shared.open(release.pageURL)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(version.description, forKey: Self.skippedVersionKey)
        default:
            break
        }
    }

    private func install(_ release: AppRelease, version: AppVersion) async {
        let download = Task { try await AppUpdateService.downloadAndPrepare(release) }
        showProgress(version: version) { download.cancel() }
        let result = await download.result
        progressPanel?.close()
        progressPanel = nil
        guard !download.isCancelled else { return }

        do {
            let app = try result.get()
            guard activeArchiveOperations == 0 else {
                throw AppUpdateError(ArchiveText.localized("Gerade läuft ein Import oder ein Archivvorgang. Starte das Update danach erneut."))
            }
            try AppUpdateService.startInstaller(for: app)
            // Open sheets would otherwise block quitting.
            NSApp.windows.forEach { $0.preventsApplicationTerminationWhenModal = false }
            NSApp.terminate(nil)
        } catch {
            showMessage(ArchiveText.localized("Update fehlgeschlagen"), error.localizedDescription)
        }
    }

    private func showProgress(version: AppVersion, onCancel: @escaping () -> Void) {
        let view = VStack(alignment: .leading, spacing: 12) {
            Text(ArchiveText.format("Version %@ wird geladen und geprüft …", version.description))
            ProgressView().progressViewStyle(.linear)
            HStack {
                Spacer()
                Button(ArchiveText.localized("Abbrechen"), role: .cancel, action: onCancel)
            }
        }
        .padding(20)
        .frame(width: 380)
        let panel = NSPanel(contentViewController: NSHostingController(rootView: view))
        panel.styleMask = [.titled]
        panel.title = ArchiveText.localized("Update")
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        progressPanel = panel
    }

    private func showMessage(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
