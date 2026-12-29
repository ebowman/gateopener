import Foundation
import Testing
@testable import GateOpenerCore

/// What happened, in order, with the persisted setting at that moment.
private final class Journal: @unchecked Sendable {
    let settings = AppSettings(
        defaults: UserDefaults(suiteName: "TelemetryConsentTests-\(UUID().uuidString)")!
    )
    private let lock = NSLock()
    private var stored: [String] = []

    func add(_ event: String) {
        let entry = "\(event) enabled=\(settings.telemetryEnabled)"
        lock.withLock { stored.append(entry) }
    }

    var events: [String] { lock.withLock { stored } }
}

private struct FakeSink: TelemetrySink {
    let journal: Journal
    func send(_ signal: TelemetrySignal) {
        journal.add("\(signal.name) \(signal.parameters["setting"] ?? "")=\(signal.parameters["value"] ?? "")")
    }
    func stop() { journal.add("stop") }
}

struct TelemetryConsentControllerTests {
    private let off = "GateOpener.settings.changed telemetry=off enabled=true"
    private let on = "GateOpener.settings.changed telemetry=on enabled=true"
    private let stop = "stop enabled=false"
    private let start = "start enabled=true"

    private func make(
        appID: String = "app",
        startedAtLaunch: Bool = true,
        enabled: Bool = true
    ) -> (Journal, DeferredTelemetrySink, TelemetryConsentController) {
        let journal = Journal()
        let settings = journal.settings
        settings.telemetryEnabled = enabled
        let sink = DeferredTelemetrySink(
            isAllowed: { !appID.isEmpty && settings.telemetryEnabled },
            makeSink: {
                journal.add("start")
                return FakeSink(journal: journal)
            }
        )
        let recorder = TelemetryRecorder(sink: sink, isEnabled: { settings.telemetryEnabled })
        if startedAtLaunch { sink.startIfAllowed() }
        return (journal, sink, TelemetryConsentController(settings: settings, recorder: recorder, sink: sink))
    }

    @Test func turningOffRecordsThenPersistsThenStops() {
        let (journal, _, consent) = make()
        consent.setEnabled(false)
        #expect(journal.events == [start, off, stop])
        #expect(!consent.isEnabled)
    }

    @Test func turningOnPersistsThenStartsThenRecords() {
        let (journal, _, consent) = make(enabled: false)
        #expect(journal.events.isEmpty)
        consent.setEnabled(true)
        #expect(journal.events == [start, on])
        #expect(consent.isEnabled)
    }

    @Test func repeatedTogglingRestartsAndIgnoresUnchangedValues() {
        let (journal, _, consent) = make()
        for value in [true, false, false, true, true, false, true] {
            consent.setEnabled(value)
        }
        #expect(journal.events == [start, off, stop, start, on, off, stop, start, on])
    }

    @Test func nothingIsSentWhileStopped() {
        let (journal, sink, consent) = make()
        consent.setEnabled(false)
        sink.send(.settingsChanged(setting: .telemetry, value: .on))
        #expect(journal.events == [start, off, stop])
    }

    @Test func emptyAppIDStartsNothing() {
        let (journal, _, consent) = make(appID: "")
        consent.setEnabled(false)
        consent.setEnabled(true)
        consent.setEnabled(false)
        #expect(journal.events.isEmpty)
        #expect(!consent.isEnabled)
    }

    @Test func persistsWithoutRecorderOrSink() {
        let journal = Journal()
        let consent = TelemetryConsentController(settings: journal.settings, recorder: nil, sink: nil)
        consent.setEnabled(false)
        #expect(!journal.settings.telemetryEnabled)
    }

    @Test func reconcileFollowsASettingChangedElsewhere() {
        let (journal, sink, _) = make()
        journal.settings.telemetryEnabled = false
        sink.reconcile()
        sink.reconcile()
        journal.settings.telemetryEnabled = true
        sink.reconcile()
        #expect(journal.events == [start, stop, start])
    }
}
