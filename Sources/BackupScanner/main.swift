import Foundation

struct BackupEntry: Codable {
    let relativePath: String
    let size: Int64
    let kind: String
}

struct ScanReport: Codable {
    let scannedAt: Date
    let backupRootName: String
    let fileCount: Int
    let totalBytes: Int64
    let manifestCandidates: [String]
    let whatsappCandidates: [BackupEntry]
    let databaseCandidates: [BackupEntry]
}

enum ScanError: Error, CustomStringConvertible {
    case missingPath
    case unreadableDirectory(String)

    var description: String {
        switch self {
        case .missingPath:
            return "Bitte einen lokalen iOS-Backup-Ordner als Argument angeben."
        case .unreadableDirectory(let path):
            return "Der Ordner kann nicht gelesen werden: \(path)"
        }
    }
}

func classify(_ url: URL, relativePath: String, size: Int64) -> BackupEntry? {
    let name = url.lastPathComponent.lowercased()
    let path = relativePath.lowercased()
    let isWhatsApp = path.contains("whatsapp") ||
        name.contains("chatstorage") || name.contains("message") && path.contains("whatsapp")

    if isWhatsApp {
        return BackupEntry(relativePath: relativePath, size: size, kind: "WhatsApp-Kandidat")
    }

    if [".sqlite", ".db", ".plist"].contains(url.pathExtension.lowercased()) ||
        name == "manifest.db" || name == "manifest.plist" {
        return BackupEntry(relativePath: relativePath, size: size, kind: "Datenbank/Manifest-Kandidat")
    }

    return nil
}

func scan(root: URL) throws -> ScanReport {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw ScanError.unreadableDirectory(root.path)
    }

    guard let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else {
        throw ScanError.unreadableDirectory(root.path)
    }

    var fileCount = 0
    var totalBytes: Int64 = 0
    var whatsapp: [BackupEntry] = []
    var databases: [BackupEntry] = []
    var manifests: [String] = []

    for case let url as URL in enumerator {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { continue }

        let size = Int64(values?.fileSize ?? 0)
        let relativePath = String(url.path.dropFirst(root.path.count + 1))
        fileCount += 1
        totalBytes += size

        let name = url.lastPathComponent.lowercased()
        if name == "manifest.db" || name == "manifest.plist" || name == "info.plist" {
            manifests.append(relativePath)
        }

        guard let entry = classify(url, relativePath: relativePath, size: size) else { continue }
        if entry.kind == "WhatsApp-Kandidat" {
            whatsapp.append(entry)
        } else {
            databases.append(entry)
        }
    }

    return ScanReport(
        scannedAt: Date(),
        backupRootName: root.lastPathComponent,
        fileCount: fileCount,
        totalBytes: totalBytes,
        manifestCandidates: manifests.sorted(),
        whatsappCandidates: whatsapp.sorted { $0.relativePath < $1.relativePath },
        databaseCandidates: databases.sorted { $0.relativePath < $1.relativePath }
    )
}

func humanSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

do {
    guard CommandLine.arguments.count == 2 else { throw ScanError.missingPath }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
    let report = try scan(root: root)

    print("Backup: \(report.backupRootName)")
    print("Dateien: \(report.fileCount) (\(humanSize(report.totalBytes)))")
    print("Manifest-Dateien: \(report.manifestCandidates.count)")
    for path in report.manifestCandidates { print("  • \(path)") }
    print("WhatsApp-Kandidaten: \(report.whatsappCandidates.count)")
    for entry in report.whatsappCandidates {
        print("  • \(entry.relativePath) — \(humanSize(entry.size))")
    }
    print("Weitere Datenbank-Kandidaten: \(report.databaseCandidates.count)")
    for entry in report.databaseCandidates {
        print("  • \(entry.relativePath) — \(humanSize(entry.size))")
    }

    if report.whatsappCandidates.isEmpty {
        print("\nKeine WhatsApp-Datei anhand ihres Dateinamens/Pfads erkannt. iOS-Backups speichern Dateien oft unter Hash-Namen; ein genauer Abgleich benötigt deshalb das Manifest.")
    }
} catch {
    fputs("Fehler: \(error)\nAufruf: swift run wa-backup-scan /Pfad/zum/iOS-Backup\n", stderr)
    exit(2)
}
