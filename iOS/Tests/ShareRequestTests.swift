import XCTest
@testable import GateOpener
import GateOpenerCore

final class ShareRequestTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareRequestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testWritesTextToFile() throws {
        let request = ShareRequest.make(text: "log ü", prefix: ShareLogFile.videoLogPrefix, directory: directory)
        guard case .file(let url)? = request?.content else { return XCTFail("expected a file") }
        XCTAssertTrue(url.lastPathComponent.hasPrefix(ShareLogFile.videoLogPrefix))
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "log ü")
    }

    func testFallsBackToStringWhenWriteFails() {
        let request = ShareRequest.make(
            text: "log", prefix: ShareLogFile.videoLogPrefix,
            directory: directory.appendingPathComponent("missing"))
        XCTAssertEqual(request?.content, .text("log"))
    }

    func testNothingToShare() {
        XCTAssertNil(ShareRequest.make(text: nil, prefix: ShareLogFile.videoLogPrefix, directory: directory))
        XCTAssertNil(ShareRequest.make(text: "", prefix: ShareLogFile.videoLogPrefix, directory: directory))
    }

    func testRemovesOnlyStaleFilesWithPrefix() throws {
        let stale = directory.appendingPathComponent("\(ShareLogFile.videoLogPrefix)a.txt")
        let other = directory.appendingPathComponent("other.txt")
        for url in [stale, other] {
            try Data().write(to: url)
        }
        ShareRequest.removeStaleFiles(
            prefix: ShareLogFile.videoLogPrefix,
            now: Date().addingTimeInterval(ShareLogFile.maxAge + 60),
            directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }
}
