import Foundation
import GateOpenerCore
import Testing

@MainActor
private final class Fixture {
    var time = Date(timeIntervalSince1970: 1_000)
    var reports: [FinishedVideoSession] = []
    let counter = VideoAttemptCounter()

    func tally() -> VideoSessionTally {
        VideoSessionTally(
            attemptCounter: counter,
            now: { self.time },
            report: { self.reports.append($0) }
        )
    }

    func advance(_ seconds: TimeInterval) { time += seconds }
}

@MainActor
@Suite struct VideoSessionTallyTests {
    @Test func successToHardTimeout() {
        let f = Fixture()
        let tally = f.tally()
        tally.networkKnown(.wifi)
        tally.stunResolved(.fresh)
        tally.offerSent()
        f.advance(3)
        tally.firstFrame()
        tally.pairSelected(.relay)
        f.advance(32)
        tally.ended(.hardTimeout)

        #expect(tally.wasOfferSent)
        #expect(f.reports.count == 1)
        #expect(f.reports.first?.viewSignal == .videoSession(
            firstFrame: .twoToFour, end: .hardTimeout, errorCategory: .none,
            streamed: .overThirty, pair: .relay, network: .wifi, attempt: .one,
            cooldownWait: nil, stun: .fresh
        ))
        #expect(f.reports.first?.duration == .overThirty)
    }

    @Test(arguments: [
        VideoSessionEnd.userClosed, .hardTimeout, .doorEnded, .superseded,
        .failed(.doorBusy), .failed(.noFirstFrame), .failed(.mediaStall), .failed(.iceFailed),
        .failed(.stunTimeout), .failed(.signalingFailed), .failed(.auth), .failed(.offline),
        .failed(.other),
    ])
    func everyEndCause(_ end: VideoSessionEnd) {
        let f = Fixture()
        f.tally().ended(end)
        let parameters = f.reports.first?.viewSignal.parameters
        #expect(parameters?["end"] == end.telemetryEnd.rawValue)
        #expect(parameters?["errorCategory"] == end.errorCategory.rawValue)
        if case .failed(let category) = end {
            #expect(parameters?["end"] == "failed")
            #expect(parameters?["errorCategory"] == category.rawValue)
        } else {
            #expect(parameters?["errorCategory"] == "none")
        }
        #expect(parameters?["firstFrame"] == "none")
        #expect(parameters?["streamed"] == "none")
        #expect(parameters?["cooldownWait"] == "none")
        #expect(parameters?["pair"] == "unknown")
        #expect(parameters?["network"] == "unknown")
        #expect(parameters?["stun"] == "none")
    }

    @Test(arguments: [
        (24.9, VideoSessionEnd.failed(.mediaStall)),
        (25.0, .doorEnded),
        (25.1, .doorEnded),
    ])
    func stallIsTheDoorCutFromTheThresholdOn(streamed: Double, expected: VideoSessionEnd) {
        let f = Fixture()
        let tally = f.tally()
        // Time before the first frame must not count.
        f.advance(8)
        tally.firstFrame()
        f.advance(streamed)
        tally.ended(.failed(.mediaStall))
        #expect(VideoSessionTally.doorCutStreamingThreshold == 25)
        #expect(f.reports.first?.end == expected)
        #expect(f.reports.first?.viewSignal.parameters["errorCategory"] == expected.errorCategory.rawValue)
    }

    @Test func stallWithoutAFirstFrameStaysAFailureHoweverLate() {
        let f = Fixture()
        let tally = f.tally()
        f.advance(60)
        tally.ended(.failed(.mediaStall))
        #expect(f.reports.first?.end == .failed(.mediaStall))
    }

    @Test func otherFailuresAreNotReclassified() {
        let f = Fixture()
        let tally = f.tally()
        tally.firstFrame()
        f.advance(30)
        tally.ended(.failed(.other))
        #expect(f.reports.first?.end == .failed(.other))
    }

    @Test func reportsAtMostOnceAndIgnoresLaterEvents() {
        let f = Fixture()
        let tally = f.tally()
        tally.ended(.userClosed)
        tally.firstFrame()
        tally.ended(.hardTimeout)
        #expect(f.reports.count == 1)
        #expect(f.reports.first?.end == .userClosed)
        #expect(f.reports.first?.firstFrame == nil)
    }

    @Test func releasedWithoutEndingReportsNothing() {
        let f = Fixture()
        var tally: VideoSessionTally? = f.tally()
        tally?.firstFrame()
        tally = nil
        #expect(f.reports.isEmpty)
    }

    @Test func closedDuringCooldownCountsTheTimeActuallyWaited() {
        let f = Fixture()
        let tally = f.tally()
        tally.cooldownBegan()
        f.advance(5)
        tally.ended(.userClosed)
        // The sleep returns later; it must not change anything.
        f.advance(10)
        tally.cooldownEnded()
        #expect(f.reports.count == 1)
        #expect(f.reports.first?.cooldownWait == .fourToEight)
        #expect(f.reports.first?.firstFrame == nil)
    }

    @Test func cooldownWaitsAccumulateAndExcludeTimeBetween() {
        let f = Fixture()
        let tally = f.tally()
        tally.cooldownBegan()
        f.advance(3)
        tally.cooldownEnded()
        f.advance(60)
        tally.cooldownBegan()
        f.advance(6)
        tally.cooldownEnded()
        tally.ended(.failed(.doorBusy))
        #expect(f.reports.first?.cooldownWait == .eightToFifteen)
    }

    @Test func attemptCountsConsecutiveViewsSinceTheLastFirstFrame() {
        let f = Fixture()
        f.tally().ended(.failed(.noFirstFrame))
        f.tally().ended(.superseded)
        let third = f.tally()
        third.firstFrame()
        third.ended(.hardTimeout)
        f.tally().ended(.userClosed)
        #expect(f.reports.map(\.attempt) == [.one, .two, .three, .one])
    }

    @Test func negotiationCodesAndStunSourcesMap() {
        #expect(DoorVideoNegotiationCode.allCases.map { TelemetryMapping.errorCategory(for: $0) }
            == [.stunTimeout, .iceFailed, .iceFailed, .permissionDenied])
        #expect(TelemetryMapping.stunSource(for: .fresh) == .fresh)
        #expect(TelemetryMapping.stunSource(for: .cached) == .cached)
        #expect(TelemetryMapping.stunSource(for: .none) == TelemetryStunSource.none)
    }

    @Test func pageThrowsExactlyTheCodesInTheEnum() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let page = try String(contentsOf: root.appendingPathComponent("Resources/door-video.html"), encoding: .utf8)
        for code in DoorVideoNegotiationCode.allCases {
            #expect(page.contains("\"\(code.rawValue)\""))
        }
    }
}

@MainActor
@Suite struct CallSessionTallyTests {
    @Test func connectedCallWithAudioBothWays() {
        let f = Fixture()
        let tally = f.tally()
        tally.networkKnown(.cellular)
        tally.cooldownBegan()
        f.advance(3)
        tally.cooldownEnded()
        f.advance(1)
        tally.firstFrame()
        tally.pairSelected(.relay)
        tally.audioSampled(packetsReceived: 0, packetsSent: 0)
        tally.audioSampled(packetsReceived: 40, packetsSent: 38)
        tally.micPermissionKnown(.granted)
        tally.micMuted()
        f.advance(28)
        tally.ended(.failed(.mediaStall))

        #expect(f.reports.first?.callSignal == .callSession(
            connect: .fourToEight, end: .doorEnded, errorCategory: .none,
            duration: .overThirty, audioIn: .yes, audioOut: .yes, video: .yes,
            micPermission: .granted, muted: .yes, pair: .relay, network: .cellular,
            cooldownWait: .twoToFour
        ))
    }

    @Test(arguments: [
        ([Int?](), TelemetryFlag.unknown),
        ([nil, nil], .unknown),
        ([0], .no),
        ([0, 0], .no),
        ([0, 7], .yes),
        ([7], .yes),
        ([nil, 0], .no),
        ([7, nil], .yes),
    ])
    func audioFlagPerDirection(samples: [Int?], expected: TelemetryFlag) {
        let f = Fixture()
        let tally = f.tally()
        for count in samples { tally.audioSampled(packetsReceived: count, packetsSent: nil) }
        tally.ended(.userClosed)
        let other = f.tally()
        for count in samples { other.audioSampled(packetsReceived: nil, packetsSent: count) }
        other.ended(.userClosed)

        #expect(f.reports.map(\.audioIn) == [expected, .unknown])
        #expect(f.reports.map(\.audioOut) == [.unknown, expected])
    }

    @Test(arguments: [
        VideoSessionEnd.userClosed, .hardTimeout, .doorEnded, .superseded,
        .failed(.permissionDenied), .failed(.noFirstFrame), .failed(.signalingFailed), .failed(.other),
    ])
    func everyEndCause(_ end: VideoSessionEnd) {
        let f = Fixture()
        f.tally().ended(end)
        let parameters = f.reports.first?.callSignal.parameters
        #expect(f.reports.first?.callSignal.name == "GateOpener.call.session")
        #expect(parameters?["end"] == end.telemetryEnd.rawValue)
        #expect(parameters?["errorCategory"] == end.errorCategory.rawValue)
        #expect(parameters?["connect"] == "none")
        #expect(parameters?["video"] == "no")
        #expect(parameters?["muted"] == "no")
        #expect(parameters?["audioIn"] == "unknown")
        #expect(parameters?["audioOut"] == "unknown")
        #expect(parameters?["micPermission"] == "undetermined")
    }

    @Test func reportsOnceAndIgnoresLaterCallEvents() {
        let f = Fixture()
        let tally = f.tally()
        tally.ended(.userClosed)
        tally.micMuted()
        tally.micPermissionKnown(.denied)
        tally.audioSampled(packetsReceived: 5, packetsSent: 5)
        tally.ended(.userClosed)
        #expect(f.reports.count == 1)
        #expect(f.reports.first?.muted == false)
        #expect(f.reports.first?.audioIn == .unknown)
    }
}
