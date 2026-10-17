import SwiftUI

@main
struct WhatsAppArchiveApp: App {
    var body: some Scene {
        WindowGroup {
            ArchiveView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 760)
    }
}
