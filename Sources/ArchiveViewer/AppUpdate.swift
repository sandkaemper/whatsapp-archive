import CryptoKit
import Foundation

/// A MAJOR.MINOR.PATCH version as used in VERSION and in release tags ("v1.2.3").
struct AppVersion: Comparable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

struct AppRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let downloadURL: URL
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name, digest
            case downloadURL = "browser_download_url"
        }
    }

    let tag: String
    let pageURL: URL
    let notes: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case assets
        case tag = "tag_name"
        case pageURL = "html_url"
        case notes = "body"
    }

    var version: AppVersion? { AppVersion(tag) }

    var package: Asset? {
        guard let version else { return nil }
        return assets.first { $0.name == "WhatsApp-Archiv-\(version).zip" }
    }
}

struct AppUpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Network, verification and file work of an update. Contains no user interface.
enum AppUpdateService {
    static let bundleIdentifier = "local.whatsapparchive.viewer"
    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/sandkaemper/whatsapp-archive/releases/latest")!

    static var supportURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WhatsAppArchive", isDirectory: true)
    }

    /// Development builds are never replaced.
    static var isInstalledApp: Bool {
        let path = Bundle.main.bundleURL.path
        return Bundle.main.bundleIdentifier == bundleIdentifier
            && path.hasSuffix(".app")
            && !path.contains("/.build/")
    }

    static var canReplaceInstalledApp: Bool {
        let app = Bundle.main.bundleURL
        return isInstalledApp
            && !app.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// Returns nil if no release has been published yet.
    static func latestRelease() async throws -> AppRelease? {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("WhatsApp-Archiv", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else {
            throw AppUpdateError(ArchiveText.format("Der Update-Server antwortete mit Status %@.", String(status)))
        }
        return try JSONDecoder().decode(AppRelease.self, from: data)
    }

    /// Downloads, verifies and unpacks the release. The installed app is not touched.
    static func downloadAndPrepare(_ release: AppRelease) async throws -> URL {
        guard let version = release.version, let package = release.package,
              package.downloadURL.scheme == "https",
              let digest = package.digest, digest.hasPrefix("sha256:") else {
            throw AppUpdateError(ArchiveText.localized("Das Update enthält kein prüfbares Installationspaket."))
        }
        let fileManager = FileManager.default
        let staging = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("update", isDirectory: true)
        if fileManager.fileExists(atPath: staging.path) { try fileManager.removeItem(at: staging) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

        let (temporaryURL, response) = try await URLSession.shared.download(from: package.downloadURL)
        let archive = staging.appendingPathComponent("update.zip")
        try fileManager.moveItem(at: temporaryURL, to: archive)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AppUpdateError(ArchiveText.localized("Das Update konnte nicht heruntergeladen werden."))
        }
        guard try sha256(of: archive) == digest.dropFirst("sha256:".count).lowercased() else {
            throw AppUpdateError(ArchiveText.localized("Die Prüfsumme des Updates stimmt nicht. Es wurde nichts installiert."))
        }

        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try await run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
        let app = unpacked.appendingPathComponent("WhatsApp-Archiv.app", isDirectory: true)
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == version.description else {
            throw AppUpdateError(ArchiveText.localized("Das Update enthält kein prüfbares Installationspaket."))
        }
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        try await run("/bin/sh", [updateScript(in: app).path, "prepare", app.path, supportURL.path])
        try Task.checkCancellation()
        return app
    }

    /// Starts the helper that waits for this process to quit, swaps the app and opens it again.
    static func startInstaller(for app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            updateScript(in: app).path, "install", app.path, supportURL.path,
            Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    static func sha256(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func updateScript(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Resources/Support/apply_update.sh")
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output
                process.standardError = output
                do {
                    try process.run()
                    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        throw AppUpdateError(ArchiveText.format("Das Update konnte nicht vorbereitet werden: %@", String(text.suffix(600))))
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
