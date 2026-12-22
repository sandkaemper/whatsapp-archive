// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WhatsAppArchive",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wa-backup-scan", targets: ["BackupScanner"]),
        .executable(name: "whatsapp-archive", targets: ["ArchiveViewer"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .executableTarget(name: "BackupScanner"),
        .executableTarget(name: "ArchiveViewer", dependencies: ["CSQLite"]),
        .testTarget(name: "ArchiveViewerTests", dependencies: ["ArchiveViewer"], path: "swift-tests")
    ]
)
