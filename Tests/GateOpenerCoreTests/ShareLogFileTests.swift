import Foundation
import Testing
@testable import GateOpenerCore

struct ShareLogFileTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC

    private func file(_ name: String, age: TimeInterval?) -> (url: URL, modified: Date?) {
        (URL(fileURLWithPath: "/tmp/x/\(name)"), age.map { now.addingTimeInterval(-$0) })
    }

    @Test func fileNameUsesPrefixAndTimestamp() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(ShareLogFile.fileName(prefix: ShareLogFile.videoLogPrefix, date: now, timeZone: utc)
            == "GateOpener-video-log-20231114-221320.txt")
        #expect(ShareLogFile.fileName(prefix: ShareLogFile.openHistoryPrefix, date: now, timeZone: utc)
            == "GateOpener-open-history-20231114-221320.txt")
    }

    @Test func staleFilterKeepsRecentUndatedAndForeignFiles() {
        let files = [
            file("GateOpener-video-log-old.txt", age: ShareLogFile.maxAge + 1),
            file("GateOpener-video-log-edge.txt", age: ShareLogFile.maxAge),
            file("GateOpener-video-log-new.txt", age: 60),
            file("GateOpener-video-log-undated.txt", age: nil),
            file("GateOpener-open-history-old.txt", age: ShareLogFile.maxAge * 3),
            file("other.txt", age: ShareLogFile.maxAge * 3),
        ]
        let stale = ShareLogFile.staleFiles(files, prefix: ShareLogFile.videoLogPrefix, now: now)
        #expect(stale.map(\.lastPathComponent) == ["GateOpener-video-log-old.txt"])
    }
}
