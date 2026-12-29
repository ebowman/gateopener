import Foundation
import Testing
@testable import GateOpenerCore

struct TelemetrySignalTests {
    private static let allowedKeys: Set<String> = [
        "source", "outcome", "errorCategory", "attempts", "duration", "network", "mode", "trigger",
        "firstFrame", "end", "streamed", "pair", "attempt", "cooldownWait", "stun", "connect",
        "audioIn", "audioOut", "video", "micPermission", "muted", "reason", "setting", "value",
    ]

    /// Every case of an enum, followed by nil (for optional arguments).
    private func orNil<T: CaseIterable>(_: T.Type) -> [T?] {
        T.allCases.map { Optional($0) } + [nil]
    }

    /// Each factory, with every argument swept through every case of its enum
    /// while the others stay fixed.
    private func allSignals() -> [TelemetrySignal] {
        typealias S = TelemetrySignal
        var out: [S] = []

        func gate(
            source: TelemetryOpenSource = .appButton, outcome: TelemetryOutcome = .success,
            errorCategory: TelemetryErrorCategory = .none, attempts: TelemetryCountBucket = .one,
            duration: TelemetryDurationBucket = .oneToTwo, network: TelemetryNetwork = .wifi
        ) -> S {
            .gateOpen(source: source, outcome: outcome, errorCategory: errorCategory,
                      attempts: attempts, duration: duration, network: network)
        }
        out += TelemetryOpenSource.allCases.map { gate(source: $0) }
        out += TelemetryOutcome.allCases.map { gate(outcome: $0) }
        out += TelemetryErrorCategory.allCases.map { gate(errorCategory: $0) }
        out += TelemetryCountBucket.allCases.map { gate(attempts: $0) }
        out += TelemetryDurationBucket.allCases.map { gate(duration: $0) }
        out += TelemetryNetwork.allCases.map { gate(network: $0) }

        func video(
            trigger: TelemetryVideoTrigger? = nil, firstFrame: TelemetryDurationBucket? = .oneToTwo,
            end: TelemetryVideoEnd = .userClosed, errorCategory: TelemetryErrorCategory = .none,
            streamed: TelemetryDurationBucket? = .eightToFifteen, pair: TelemetryPairType = .relay,
            network: TelemetryNetwork = .wifi, attempt: TelemetryCountBucket = .one,
            cooldownWait: TelemetryDurationBucket? = nil, stun: TelemetryStunSource = .fresh
        ) -> S {
            .videoSession(trigger: trigger, firstFrame: firstFrame, end: end,
                          errorCategory: errorCategory, streamed: streamed, pair: pair,
                          network: network, attempt: attempt, cooldownWait: cooldownWait, stun: stun)
        }
        out += orNil(TelemetryVideoTrigger.self).map { video(trigger: $0) }
        out += orNil(TelemetryDurationBucket.self).map { video(firstFrame: $0) }
        out += TelemetryVideoEnd.allCases.map { video(end: $0) }
        out += TelemetryErrorCategory.allCases.map { video(errorCategory: $0) }
        out += orNil(TelemetryDurationBucket.self).map { video(streamed: $0) }
        out += TelemetryPairType.allCases.map { video(pair: $0) }
        out += TelemetryNetwork.allCases.map { video(network: $0) }
        out += TelemetryCountBucket.allCases.map { video(attempt: $0) }
        out += orNil(TelemetryDurationBucket.self).map { video(cooldownWait: $0) }
        out += TelemetryStunSource.allCases.map { video(stun: $0) }

        func call(
            connect: TelemetryDurationBucket? = .oneToTwo, end: TelemetryVideoEnd = .userClosed,
            errorCategory: TelemetryErrorCategory = .none,
            duration: TelemetryDurationBucket = .eightToFifteen, audioIn: TelemetryFlag = .yes,
            audioOut: TelemetryFlag = .yes, videoFlag: TelemetryFlag = .yes,
            micPermission: TelemetryMicPermission = .granted, muted: TelemetryFlag = .no,
            pair: TelemetryPairType = .relay, network: TelemetryNetwork = .wifi,
            cooldownWait: TelemetryDurationBucket? = nil
        ) -> S {
            .callSession(connect: connect, end: end, errorCategory: errorCategory,
                         duration: duration, audioIn: audioIn, audioOut: audioOut, video: videoFlag,
                         micPermission: micPermission, muted: muted, pair: pair, network: network,
                         cooldownWait: cooldownWait)
        }
        out += orNil(TelemetryDurationBucket.self).map { call(connect: $0) }
        out += TelemetryVideoEnd.allCases.map { call(end: $0) }
        out += TelemetryErrorCategory.allCases.map { call(errorCategory: $0) }
        out += TelemetryDurationBucket.allCases.map { call(duration: $0) }
        out += TelemetryFlag.allCases.map { call(audioIn: $0) }
        out += TelemetryFlag.allCases.map { call(audioOut: $0) }
        out += TelemetryFlag.allCases.map { call(videoFlag: $0) }
        out += TelemetryMicPermission.allCases.map { call(micPermission: $0) }
        out += TelemetryFlag.allCases.map { call(muted: $0) }
        out += TelemetryPairType.allCases.map { call(pair: $0) }
        out += TelemetryNetwork.allCases.map { call(network: $0) }
        out += orNil(TelemetryDurationBucket.self).map { call(cooldownWait: $0) }

        out += TelemetryOutcome.allCases.map { S.signIn(outcome: $0, errorCategory: .none) }
        out += TelemetryErrorCategory.allCases.map { S.signIn(outcome: .failure, errorCategory: $0) }
        out += TelemetrySignOutReason.allCases.map { S.signOut(reason: $0) }
        out += TelemetryUpdateTrigger.allCases.map { S.updateCheck(trigger: $0, outcome: .upToDate) }
        out += TelemetryUpdateOutcome.allCases.map { S.updateCheck(trigger: .manual, outcome: $0) }
        out += TelemetryUpdateOutcome.allCases.map { S.updateInstall(outcome: $0) }
        out += TelemetrySetting.allCases.map { S.settingsChanged(setting: $0, value: .on) }
        out += TelemetrySettingValue.allCases.map { S.settingsChanged(setting: .telemetry, value: $0) }

        return out
    }

    @Test func everyParameterValueAndKeyIsFromTheClosedSet() throws {
        let pattern = try Regex(#"^[A-Za-z0-9<>.+\-]{1,24}$"#)
        for signal in allSignals() {
            for (key, value) in signal.parameters {
                #expect(Self.allowedKeys.contains(key), "\(signal.name): key \(key)")
                #expect(value.wholeMatch(of: pattern) != nil, "\(signal.name): \(key)=\(value)")
            }
        }
    }

    @Test func signalNamesAreTheCatalogue() {
        #expect(Set(allSignals().map(\.name)) == [
            "GateOpener.gate.open", "GateOpener.video.session", "GateOpener.call.session",
            "GateOpener.auth.signIn", "GateOpener.auth.signOut", "GateOpener.update.check",
            "GateOpener.update.install", "GateOpener.settings.changed",
        ])
    }

    @Test func absentOptionalsAreSentAsNoneAndAbsentTriggerIsOmitted() {
        let signal = TelemetrySignal.videoSession(
            firstFrame: nil, end: .userClosed, errorCategory: .none, streamed: nil,
            pair: .unknown, network: .unknown, attempt: .one, cooldownWait: nil, stun: .none
        )
        #expect(signal.parameters["firstFrame"] == "none")
        #expect(signal.parameters["streamed"] == "none")
        #expect(signal.parameters["cooldownWait"] == "none")
        #expect(signal.parameters["mode"] == "view")
        #expect(signal.parameters["trigger"] == nil)
    }
}
