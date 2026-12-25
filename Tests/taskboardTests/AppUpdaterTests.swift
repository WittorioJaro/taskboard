import CryptoKit
import Foundation
import XCTest
@testable import taskboard

final class AppUpdaterTests: XCTestCase {
    func testOffersOnlyNewerReleasesWithAnApp() throws {
        let release = try decode(tag: "v1.10.0", asset: "taskboard.zip")
        XCTAssertTrue(release.isNewer(than: "1.9.2"))
        XCTAssertFalse(release.isNewer(than: "1.10.0"))
        XCTAssertFalse(release.isNewer(than: "1.11"))
        XCTAssertFalse(try decode(tag: "v2.0", asset: "notes.txt").isNewer(than: "1.0"))
    }

    func testUnpacksOnlyTheExpectedIntactApp() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = try makeArchive(in: work, version: "2.0", identifier: "test.app")
        let digest = "sha256:" + SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        func unpack(_ digest: String, _ version: String, _ identifier: String) throws -> URL {
            let target = work.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            return try AppUpdater.unpack(archive, digest: digest, version: version, bundleIdentifier: identifier, into: target)
        }

        XCTAssertEqual(try unpack(digest, "2.0", "test.app").lastPathComponent, "taskboard.app")
        XCTAssertThrowsError(try unpack("sha256:00", "2.0", "test.app"))
        XCTAssertThrowsError(try unpack(digest, "3.0", "test.app"))
        XCTAssertThrowsError(try unpack(digest, "2.0", "other.app"))
    }

    private func decode(tag: String, asset: String) throws -> AppUpdater.Release {
        try JSONDecoder().decode(AppUpdater.Release.self, from: Data("""
        {"tag_name": "\(tag)", "assets": [{"name": "\(asset)", "browser_download_url": "https://example.invalid/a", "digest": null}]}
        """.utf8))
    }

    private func makeArchive(in work: URL, version: String, identifier: String) throws -> URL {
        let app = work.appendingPathComponent("taskboard.app")
        let binary = app.appendingPathComponent("Contents/MacOS/taskboard")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "taskboard"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        let archive = work.appendingPathComponent("taskboard.zip")
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", app.path, archive.path)
        return archive
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, tool)
    }
}
