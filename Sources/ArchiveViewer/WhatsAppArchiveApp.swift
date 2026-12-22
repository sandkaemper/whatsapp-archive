import SwiftUI
import AppKit

@main
struct WhatsAppArchiveApp: App {
    @NSApplicationDelegateAdaptor(ArchiveApplicationDelegate.self) private var applicationDelegate

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some Scene {
        WindowGroup("WhatsApp-Archiv \(Self.version)") {
            ArchiveView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(ArchiveText.localized("Nach Updates suchen …")) {
                    UpdateController.shared.check(userInitiated: true)
                }
            }
        }
    }
}

private final class ArchiveApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            self.bringMainWindowForward()
            UpdateController.shared.applicationDidLaunch()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        sender.activate(ignoringOtherApps: true)
        guard hasVisibleWindows else { return false }
        bringMainWindowForward()
        return true
    }

    private func bringMainWindowForward() {
        let windows = NSApp.windows.filter { $0.canBecomeMain && $0.styleMask.contains(.titled) }
        guard let window = windows.first(where: { !$0.isMiniaturized }) ?? windows.first else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }
}
