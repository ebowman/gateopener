import Foundation
import Testing
@testable import GateOpenerCore

private final class FakeSink: TelemetrySink, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TelemetrySignal] = []
    func send(_ signal: TelemetrySignal) { lock.withLock { stored.append(signal) } }
    var signals: [TelemetrySignal] { lock.withLock { stored } }
}

private func makeRecorder() -> (FakeSink, TelemetryRecorder) {
    let sink = FakeSink()
    return (sink, TelemetryRecorder(sink: sink, isEnabled: { true }))
}

private func makeSettings() -> AppSettings {
    let suite = "AccountTelemetryTests-\(UUID().uuidString)"
    return AppSettings(defaults: UserDefaults(suiteName: suite)!)
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SignInTelemetryTests {
    private func makeController(
        tokens: MockTokenResolving = MockTokenResolving(),
        gates: MockGateOpening = MockGateOpening(),
        settings: AppSettings = makeSettings()
    ) -> (FakeSink, GateController) {
        let (sink, recorder) = makeRecorder()
        let controller = GateController(
            gateClient: gates,
            tokenManager: tokens,
            credentialStore: MockCredentialStore(),
            appSettings: settings
        )
        controller.telemetryRecorder = recorder
        return (sink, controller)
    }

    private func gateMock() -> MockGateOpening {
        let gates = MockGateOpening()
        gates.discoverResult = .success([
            Endpoint(endpointId: "apt-1.gate", friendlyName: "Gate", capabilities: ["PowerController"], displayCategories: ["LOCK_GENERIC"])
        ])
        return gates
    }

    @Test func successfulSignInRecordsOnce() async throws {
        let (sink, controller) = makeController(gates: gateMock())
        try await controller.performFirstTimeSetup(username: "u", password: "p")
        #expect(sink.signals == [.signIn(outcome: .success, errorCategory: .none)])
    }

    @Test func rejectedPasswordRecordsAuthFailureOnly() async {
        let tokens = MockTokenResolving()
        tokens.result = .failure(ComelitError.invalidCredentials)
        let (sink, controller) = makeController(tokens: tokens)
        await #expect(throws: ComelitError.self) {
            try await controller.performFirstTimeSetup(username: "u", password: "p")
        }
        #expect(sink.signals == [.signIn(outcome: .failure, errorCategory: .auth)])
    }

    @Test func cancelledSignInIsNotAFailure() async {
        let tokens = MockTokenResolving()
        tokens.result = .failure(CancellationError())
        let (sink, controller) = makeController(tokens: tokens)
        await #expect(throws: CancellationError.self) {
            try await controller.performFirstTimeSetup(username: "u", password: "p")
        }
        #expect(sink.signals == [.signIn(outcome: .cancelled, errorCategory: .none)])
    }

    @Test(arguments: [true, false])
    func cancelledRequestIsNotAFailure(wrapped: Bool) async {
        let tokens = MockTokenResolving()
        tokens.result = .failure(
            wrapped
                ? ComelitError.network("cancelled", code: NSURLErrorCancelled)
                : URLError(.cancelled)
        )
        let (sink, controller) = makeController(tokens: tokens)
        await #expect(throws: (any Error).self) {
            try await controller.performFirstTimeSetup(username: "u", password: "p")
        }
        #expect(sink.signals == [.signIn(outcome: .cancelled, errorCategory: .none)])
    }

    /// Non-default settings, so a reset routed through a recording setter
    /// would add a `settingsChanged` signal.
    @Test func userSignOutRecordsReasonUser() {
        let settings = makeSettings()
        settings.shortcutPreference = .custom(.defaultChord)
        settings.automaticUpdateChecksEnabled = false
        settings.showOpenConfirmationOverlay = false
        settings.autoShowDoorVideoOnOpen = false
        settings.notifyOnOpenSuccess = false
        let (sink, controller) = makeController(settings: settings)
        controller.signOut()
        #expect(sink.signals == [.signOut(reason: .user)])
    }

    @Test func shortcutChangesRecordOnlyRealChanges() {
        let (sink, controller) = makeController()
        controller.setShortcutPreference(.unset)
        controller.setShortcutPreference(.custom(.defaultChord))
        controller.setShortcutPreference(.disabled)
        controller.setShortcutPreference(.disabled)
        controller.setShortcutPreference(.unset)
        #expect(sink.signals == [
            .settingsChanged(setting: .globalHotkey, value: .off),
            .settingsChanged(setting: .globalHotkey, value: .on),
        ])
    }

    @Test func toggleSettingsRecordOnlyRealChanges() {
        let (sink, recorder) = makeRecorder()
        recorder.recordSettingChange(.launchAtLogin, from: false, to: false)
        recorder.recordSettingChange(.launchAtLogin, from: false, to: true)
        recorder.recordSettingChange(.automaticUpdateChecks, from: true, to: false)
        #expect(sink.signals == [
            .settingsChanged(setting: .launchAtLogin, value: .on),
            .settingsChanged(setting: .automaticUpdateChecks, value: .off),
        ])
    }
}

struct UpdateInstallTelemetryTests {
    @Test func firstLaunchStoresAndRecordsNothing() {
        let (sink, recorder) = makeRecorder()
        let settings = makeSettings()
        recorder.recordLaunch(version: "1.0.0", settings: settings)
        #expect(sink.signals.isEmpty)
        #expect(settings.lastLaunchedVersion == "1.0.0")
    }

    @Test func sameVersionRecordsNothing() {
        let (sink, recorder) = makeRecorder()
        let settings = makeSettings()
        settings.lastLaunchedVersion = "1.0.0"
        recorder.recordLaunch(version: "1.0.0", settings: settings)
        #expect(sink.signals.isEmpty)
    }

    @Test(arguments: ["1.1.0", "0.9.0"])
    func upgradeOrDowngradeRecordsInstalledOnce(version: String) {
        let (sink, recorder) = makeRecorder()
        let settings = makeSettings()
        settings.lastLaunchedVersion = "1.0.0"
        recorder.recordLaunch(version: version, settings: settings)
        recorder.recordLaunch(version: version, settings: settings)
        #expect(sink.signals == [.updateInstall(outcome: .installed)])
    }

    @Test func versionIsStoredWhileOptedOut() {
        let sink = FakeSink()
        let recorder = TelemetryRecorder(sink: sink, isEnabled: { false })
        let settings = makeSettings()
        settings.lastLaunchedVersion = "1.0.0"
        recorder.recordLaunch(version: "1.1.0", settings: settings)
        #expect(settings.lastLaunchedVersion == "1.1.0")
        #expect(sink.signals.isEmpty)
    }

    @Test func unknownVersionIsIgnored() {
        let (sink, recorder) = makeRecorder()
        let settings = makeSettings()
        settings.lastLaunchedVersion = "1.0.0"
        recorder.recordLaunch(version: "", settings: settings)
        #expect(sink.signals.isEmpty)
        #expect(settings.lastLaunchedVersion == "1.0.0")
    }

    @Test func lastLaunchedVersionSurvivesReset() {
        let settings = makeSettings()
        settings.lastLaunchedVersion = "1.0.0"
        settings.reset()
        #expect(settings.lastLaunchedVersion == "1.0.0")
    }
}
