import SwiftUI

@main
struct WhatsAppArchiveApp: App {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    var body: some Scene {
        WindowGroup("WhatsApp-Archiv \(Self.version)") {
            ArchiveView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
    }
}
