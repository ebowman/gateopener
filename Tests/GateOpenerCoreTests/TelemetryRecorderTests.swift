import Foundation
import Testing
@testable import GateOpenerCore

struct TelemetryRecorderTests {
    private final class FakeSink: TelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private var signals: [TelemetrySignal] = []

        var received: [TelemetrySignal] { lock.withLock { signals } }

        func send(_ signal: TelemetrySignal) {
            lock.withLock { signals.append(signal) }
        }
    }

    @Test func disabledRecorderSendsNothing() {
        let sink = FakeSink()
        let recorder = TelemetryRecorder(sink: sink, isEnabled: { false })

        recorder.record(.signOut(reason: .user))

        #expect(sink.received.isEmpty)
    }

    @Test func togglingEnabledAtRuntimeAppliesToTheNextRecord() {
        let suiteName = "ie.boboco.GateOpener.tests.\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suiteName)!)
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let sink = FakeSink()
        let recorder = TelemetryRecorder(sink: sink, isEnabled: { settings.telemetryEnabled })

        recorder.record(.signOut(reason: .user))
        settings.telemetryEnabled = false
        recorder.record(.signOut(reason: .tokenRejected))
        settings.telemetryEnabled = true
        recorder.record(.signIn(outcome: .success, errorCategory: .none))

        #expect(sink.received == [
            .signOut(reason: .user),
            .signIn(outcome: .success, errorCategory: .none),
        ])
    }
}
