import Foundation
import Testing
@testable import GateOpenerCore

struct TelemetryStartPolicyTests {
    @Test(arguments: ["", "app-id"], [nil, "ie.boboco.GateOpener", "ie.boboco.GateOpener.debug"] as [String?])
    func initialisesOnlyWhenEveryConditionHolds(appID: String, bundleIdentifier: String?) {
        for isTestRun in [false, true] {
            for telemetryEnabled in [false, true] {
                let expected = appID == "app-id" && bundleIdentifier == "ie.boboco.GateOpener"
                    && !isTestRun && telemetryEnabled
                #expect(TelemetryStartPolicy.shouldInitialise(
                    appID: appID,
                    bundleIdentifier: bundleIdentifier,
                    isTestRun: isTestRun,
                    telemetryEnabled: telemetryEnabled
                ) == expected)
            }
        }
    }

    @Test(arguments: [TelemetryStartPolicy.iOSBundleIdentifier, TelemetryStartPolicy.watchBundleIdentifier])
    func eachAppInitialisesOnlyUnderItsOwnIdentifier(expected: String) {
        func decide(_ actual: String?, isTestRun: Bool = false, telemetryEnabled: Bool = true) -> Bool {
            TelemetryStartPolicy.shouldInitialise(
                appID: "app-id",
                bundleIdentifier: actual,
                expectedBundleIdentifier: expected,
                isTestRun: isTestRun,
                telemetryEnabled: telemetryEnabled,
                provisioningReceived: true
            )
        }
        #expect(decide(expected))
        #expect(!decide(expected, isTestRun: true))
        #expect(!decide(expected, telemetryEnabled: false))
        #expect(!decide(nil))
        #expect(!decide("ie.boboco.GateOpener.widget"))
        #expect(!decide("ie.boboco.GateOpener.watchkitapp.widget"))
    }

    @Test func bundleIdentifiersMatchTheAppTargets() {
        #expect(TelemetryStartPolicy.iOSBundleIdentifier == "ie.boboco.GateOpener")
        #expect(TelemetryStartPolicy.watchBundleIdentifier == "ie.boboco.GateOpener.watchkitapp")
    }

    @Test func detectsTestMockAndVerificationRuns() {
        #expect(!TelemetryStartPolicy.isTestRun(environment: [:], isXCTestLoaded: false))
        #expect(TelemetryStartPolicy.isTestRun(environment: [:], isXCTestLoaded: true))
        for key in ["GATEOPENER_MOCK", "GATEOPENER_MOCK_SELFTEST", "GATEOPENER_VERIFY_DOOR_VIDEO"] {
            #expect(TelemetryStartPolicy.isTestRun(environment: [key: "1"], isXCTestLoaded: false))
        }
        #expect(TelemetryStartPolicy.isTestRun(
            environment: ["XCTestConfigurationFilePath": "x"], isXCTestLoaded: false))
    }
}

struct DeferredTelemetrySinkTests {
    private final class SpySink: TelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [TelemetrySignal] = []
        var signals: [TelemetrySignal] { lock.withLock { storage } }
        func send(_ signal: TelemetrySignal) { lock.withLock { storage.append(signal) } }
    }

    private final class Box: @unchecked Sendable {
        var allowed = false
        var made = 0
    }

    @Test func nothingReachesTheSinkWhenOptedOut() {
        let box = Box()
        let spy = SpySink()
        let deferred = DeferredTelemetrySink(
            isAllowed: {
                TelemetryStartPolicy.shouldInitialise(
                    appID: "app-id",
                    bundleIdentifier: TelemetryStartPolicy.watchBundleIdentifier,
                    expectedBundleIdentifier: TelemetryStartPolicy.watchBundleIdentifier,
                    isTestRun: false,
                    telemetryEnabled: false
                )
            },
            makeSink: {
                box.made += 1
                return spy
            }
        )
        let recorder = TelemetryRecorder(sink: deferred, isEnabled: { false })

        deferred.startIfAllowed()
        recorder.record(.signOut(reason: .user))
        deferred.send(.signOut(reason: .user))
        #expect(box.made == 0)
        #expect(spy.signals.isEmpty)
    }

    @Test func createsTheSinkOnceAndOnlyWhenAllowed() {
        let box = Box()
        let spy = SpySink()
        let deferred = DeferredTelemetrySink(
            isAllowed: { box.allowed },
            makeSink: {
                box.made += 1
                return spy
            }
        )
        let signal = TelemetrySignal.signOut(reason: .user)

        deferred.startIfAllowed()
        deferred.send(signal)
        #expect(box.made == 0)
        #expect(spy.signals.isEmpty)

        box.allowed = true
        deferred.startIfAllowed()
        deferred.startIfAllowed()
        deferred.send(signal)
        #expect(box.made == 1)
        #expect(spy.signals == [signal])
    }
}
