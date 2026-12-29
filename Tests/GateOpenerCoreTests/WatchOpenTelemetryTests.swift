import Foundation
import Testing
@testable import GateOpenerCore

/// Gate-open telemetry as the watch wires it: the real controller, flow,
/// applier, start policy and queue, with a fake sink and a fake gate.
@MainActor
struct WatchOpenTelemetryTests {
    private final class FakeSink: TelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [TelemetrySignal] = []
        private var starts = 0
        private var stops = 0
        var stopped: Int { lock.withLock { stops } }
        func stop() { lock.withLock { stops += 1 } }
        var signals: [TelemetrySignal] { lock.withLock { storage } }
        var made: Int { lock.withLock { starts } }
        func noteMade() { lock.withLock { starts += 1 } }
        func send(_ signal: TelemetrySignal) { lock.withLock { storage.append(signal) } }
    }

    private struct FakeGate: GateOpening {
        func discover(aptId: String?) async throws -> [Endpoint] { [] }
        func open(endpointId: String) async throws {}
    }

    private struct Token: TokenResolving {
        func accessToken() async throws -> String { "t" }
    }

    /// A watch app's telemetry objects over a throwaway defaults suite.
    private struct Watch {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "watch-open-\(UUID().uuidString)")!)
        let store = MockCredentialStore()
        let fake = FakeSink()
        let sink: DeferredTelemetrySink
        let recorder: TelemetryRecorder

        init() {
            let settings = settings
            let fake = fake
            sink = DeferredTelemetrySink(
                isAllowed: {
                    TelemetryStartPolicy.shouldInitialise(
                        appID: "app-id",
                        bundleIdentifier: TelemetryStartPolicy.watchBundleIdentifier,
                        expectedBundleIdentifier: TelemetryStartPolicy.watchBundleIdentifier,
                        isTestRun: false,
                        telemetryEnabled: settings.telemetryEnabled,
                        provisioningReceived: settings.watchProvisioningReceived
                    )
                },
                makeSink: {
                    fake.noteMade()
                    return fake
                }
            )
            recorder = TelemetryRecorder(sink: sink, isEnabled: { settings.telemetryEnabled })
            sink.startIfAllowed()
        }

        /// What the receiver does with a context from the phone.
        func receive(_ context: [String: Any]) {
            WatchProvisioningApplier(settings: settings, credentialStore: store).handle(context: context)
            sink.reconcile()
        }

        @MainActor func controller() -> GateController {
            settings.selectedEndpointId = "e"
            let controller = GateController(
                gateClient: FakeGate(), tokenManager: Token(),
                credentialStore: MockCredentialStore(), appSettings: settings,
                sleep: { _ in throw CancellationError() }
            )
            let recorder = recorder
            controller.pressReporter = { recorder.record($0.signal) }
            return controller
        }
    }

    private static func provision(at seconds: TimeInterval, telemetryEnabled: Bool = true) -> [String: Any] {
        WatchProvisioningMessage.provision(WatchProvisioningPayload(
            username: "u@example.com", password: "pw", selectedEndpointId: "e",
            selectedEndpointName: nil, aptId: nil, cachedGates: [],
            issuedAt: Date(timeIntervalSince1970: seconds), telemetryEnabled: telemetryEnabled
        )).toContext()
    }

    private func sources(_ sink: FakeSink) -> [String?] {
        sink.signals.map { $0.parameters["source"] }
    }

    @Test func watchButtonPressIsRecordedOnce() async {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        await watch.controller().openGate(source: .watch)
        #expect(sources(watch.fake) == ["watch"])
    }

    @Test func intentPressThroughTheFlowIsNotCountedByTheControllerToo() async {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        let controller = watch.controller()
        let recorder = watch.recorder
        _ = await OpenGateFlow().run(
            currentState: .idle,
            gateName: nil,
            isReachable: true,
            open: {
                await controller.openGateWithinFlow()
                return await controller.state
            },
            snapshot: WidgetSnapshotStore(defaults: UserDefaults(suiteName: "watch-open-\(UUID().uuidString)")!),
            reloadTimelines: {},
            sleep: { _ in },
            press: OpenPressTally(source: .watch, report: { recorder.record($0.signal) })
        )
        #expect(sources(watch.fake) == ["watch"])
    }

    @Test func sdkDoesNotStartBeforeProvisioningAndEarlierPressesAreDropped() async {
        let watch = Watch()
        await watch.controller().openGate(source: .watch)
        #expect(watch.fake.made == 0)
        watch.receive(Self.provision(at: 1))
        #expect(watch.fake.made == 1)
        #expect(watch.fake.signals.isEmpty)
    }

    @Test func optedOutPhoneNeverStartsTheSDK() {
        let watch = Watch()
        watch.receive(Self.provision(at: 1, telemetryEnabled: false))
        #expect(watch.settings.watchProvisioningReceived)
        #expect(watch.fake.made == 0)
    }

    @Test func payloadFromAnOldPhoneBuildCountsAsProvisionedAndEnabled() {
        let watch = Watch()
        var context = Self.provision(at: 1)
        context.removeValue(forKey: WatchProvisioningMessage.Keys.telemetryEnabled)
        watch.receive(context)
        #expect(watch.settings.watchProvisioningReceived)
        #expect(watch.settings.telemetryEnabled)
        #expect(watch.fake.made == 1)
    }

    @Test func optOutAppliedLiveStopsRecording() async {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        let controller = watch.controller()
        await controller.openGate(source: .watch)
        #expect(watch.fake.stopped == 0)
        watch.receive(Self.provision(at: 2, telemetryEnabled: false))
        #expect(watch.fake.stopped == 1)
        await controller.openGate(source: .watch)
        #expect(watch.fake.signals.count == 1)
    }

    @Test func signOutClearsTheMarker() async {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        watch.receive(WatchProvisioningMessage.signedOut(issuedAt: Date(timeIntervalSince1970: 2)).toContext())
        #expect(!watch.settings.watchProvisioningReceived)
        await watch.controller().openGate(source: .watch)
        #expect(watch.fake.signals.isEmpty)
    }

    @Test func resetClearsTheMarker() {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        watch.settings.reset()
        #expect(!watch.settings.watchProvisioningReceived)
    }

    @Test(arguments: [true, false])
    func complicationPressIsSentOnceFromTheQueueUnlessOptedOut(optedIn: Bool) {
        let watch = Watch()
        watch.receive(Self.provision(at: 1))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("q-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = OpenPressQueue(fileURL: url)
        let tally = OpenPressTally(
            source: .intent(onWatch: true, inExtension: true), report: { queue.append($0) })
        tally.finish(.success)
        #expect(watch.fake.signals.isEmpty)

        queue.drain(into: watch.recorder, isOptedIn: optedIn)
        queue.drain(into: watch.recorder, isOptedIn: true)
        #expect(sources(watch.fake) == (optedIn ? ["watchComplication"] : []))
    }

    @Test func userAllowsNeedsProvisioningOnlyOnTheWatch() {
        for enabled in [false, true] {
            for provisioned in [false, true] {
                #expect(TelemetryStartPolicy.userAllows(
                    telemetryEnabled: enabled, isWatch: true, provisioningReceived: provisioned
                ) == (enabled && provisioned))
                #expect(TelemetryStartPolicy.userAllows(
                    telemetryEnabled: enabled, isWatch: false, provisioningReceived: provisioned
                ) == enabled)
            }
        }
    }

    @Test func intentSourceDependsOnDeviceAndProcess() {
        #expect(TelemetryOpenSource.intent(onWatch: true, inExtension: true) == .watchComplication)
        #expect(TelemetryOpenSource.intent(onWatch: true, inExtension: false) == .watch)
        #expect(TelemetryOpenSource.intent(onWatch: false, inExtension: true) == .widget)
        #expect(TelemetryOpenSource.intent(onWatch: false, inExtension: false) == .shortcut)
    }
}
