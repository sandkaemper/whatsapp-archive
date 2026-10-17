import SwiftUI

@main
struct WhatsAppArchiveApp: App {
    static let version = "0.1"

    var body: some Scene {
        WindowGroup("WhatsApp-Archiv \(Self.version)") {
            ArchiveView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
    }
}
