import XCTest
@testable import ArchiveViewer

final class AppUpdateTests: XCTestCase {
    func testVersionsCompareNumerically() throws {
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.0.9")), try XCTUnwrap(AppVersion("v1.0.10")))
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.9.9")), try XCTUnwrap(AppVersion("2.0.0")))
        XCTAssertEqual(AppVersion("v1.2.3\n"), AppVersion("1.2.3"))
    }

    func testInvalidVersionsAreRejected() {
        for text in ["", "1.2", "1.2.3.4", "1.2.x", "1..3", "1.2.3-beta", "1.-2.3"] {
            XCTAssertNil(AppVersion(text), text)
        }
    }

    func testReleaseSelectsMatchingPackage() throws {
        let json = """
        {"tag_name": "v1.2.0", "html_url": "https://example.com/r", "body": null, "assets": [
          {"name": "other.zip", "browser_download_url": "https://example.com/o", "digest": null},
          {"name": "WhatsApp-Archiv-1.2.0.zip", "browser_download_url": "https://example.com/a", "digest": "sha256:ab"}
        ]}
        """
        let release = try JSONDecoder().decode(AppRelease.self, from: Data(json.utf8))
        XCTAssertEqual(release.version, AppVersion("1.2.0"))
        XCTAssertEqual(release.package?.digest, "sha256:ab")
    }

    func testSHA256() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try AppUpdateService.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
