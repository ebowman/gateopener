import Foundation
import Testing
@testable import GateOpenerCore

private final class Sink: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [FinishedOpenPress] = []
    var presses: [FinishedOpenPress] { lock.withLock { items } }
    var report: OpenPressReporter { { press in self.lock.withLock { self.items.append(press) } } }
}

/// Plays a `GateClient`: reports each scripted attempt to the press tally and
/// throws if the last one failed. No network.
private final class ScriptedGate: GateOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [[OpenAttemptOutcome]]
    private let hold: Bool
    private var opens = 0
    private var release: CheckedContinuation<Void, Never>?

    init(_ scripts: [[OpenAttemptOutcome]], hold: Bool = false) {
        self.scripts = scripts
        self.hold = hold
    }

    func discover(aptId: String?) async throws -> [Endpoint] { [] }

    func open(endpointId: String) async throws {
        let script = lock.withLock { scripts.isEmpty ? [.success(status: 202)] : scripts.removeFirst() }
        // Only the first open is held, so a press that wrongly starts its own
        // fails the test instead of hanging it.
        let holdThis = lock.withLock { () -> Bool in opens += 1; return hold && opens == 1 }
        if holdThis { await withCheckedContinuation { c in lock.withLock { release = c } } }
        for outcome in script {
            OpenPressContext.tally?.noteSendStarted()
            OpenPressContext.tally?.noteAttempt(outcome)
        }
        switch script.last {
        case .httpFailure(let status): throw ComelitError.server(status: status, body: "")
        case .transportFailure(let code): throw ComelitError.network("x", code: code)
        default: return
        }
    }

    var isHeld: Bool { lock.withLock { release != nil } }
    func releaseOpen() { lock.withLock { release }?.resume() }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 0)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

private struct Token: TokenResolving {
    var error: (any Error)?
    func accessToken() async throws -> String {
        if let error { throw error }
        return "t"
    }
}

private final class Offline: ReachabilityProviding, TelemetryNetworkProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var reachable = false
    private var onChange: (@Sendable (Bool) -> Void)?
    var isReachable: Bool { lock.withLock { reachable } }
    var telemetryNetwork: TelemetryNetwork { .cellular }
    func setOnChange(_ handler: (@Sendable (Bool) -> Void)?) { lock.withLock { onChange = handler } }
    func comeOnline() {
        let handler = lock.withLock { reachable = true; return onChange }
        handler?(true)
    }
}

@MainActor
private func makeController(
    _ gate: ScriptedGate,
    sink: Sink,
    token: Token = Token(),
    reachability: any ReachabilityProviding = AlwaysReachable(),
    queueExpires: Bool = true
) -> GateController {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "press-\(UUID().uuidString)")!)
    settings.selectedEndpointId = "e"
    let controller = GateController(
        gateClient: gate, tokenManager: token,
        credentialStore: MockCredentialStore(), appSettings: settings,
        // The queue TTL fires at once (unless `queueExpires` is false); the
        // auto-reset never does, so the flow always reads the terminal state.
        sleep: { if $0 != .seconds(45) || !queueExpires { throw CancellationError() } },
        reachability: reachability
    )
    controller.pressReporter = sink.report
    return controller
}

@MainActor
private func runFlow(
    _ controller: GateController,
    sink: Sink,
    state: GateState = .idle,
    reachable: Bool = true,
    willOpen: @escaping @MainActor () -> Void = {}
) async {
    let defaults = UserDefaults(suiteName: "press-\(UUID().uuidString)")!
    let start = Date()
    _ = await OpenGateFlow().run(
        currentState: state,
        gateName: nil,
        isReachable: reachable,
        open: {
            // Same actor as the controller: nothing runs between this and
            // the join check.
            await willOpen()
            await controller.openGateWithinFlow()
            return await controller.state
        },
        snapshot: WidgetSnapshotStore(defaults: defaults),
        reloadTimelines: {},
        sleep: { _ in },
        // A frozen clock: a busy test run must not eat the press deadline.
        now: { start },
        pressStartedAt: start,
        press: OpenPressTally(source: .widget, report: sink.report)
    )
}

@MainActor
private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = Date().addingTimeInterval(5)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("waitUntil timed out", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
    }
}

@MainActor
@Suite struct OpenPressSignalTests {
    @Test func successFirstTry() async {
        let sink = Sink()
        await makeController(ScriptedGate([]), sink: sink).openGate(source: .macMenu)
        // The scripted gate reports one accepted attempt.
        #expect(sink.presses.count == 1)
        let press = sink.presses.first
        #expect(press?.outcome == .success)
        #expect(press?.errorCategory == TelemetryErrorCategory.none)
        #expect(press?.attempts == .one)
        #expect(press?.network == .unknown)
    }

    @Test func durationIsBucketedFromPressToFinish() {
        let sink = Sink()
        let start = Date(timeIntervalSince1970: 0)
        let tally = OpenPressTally(
            source: .macMenu, startedAt: start,
            now: { start.addingTimeInterval(3) }, report: sink.report
        )
        tally.finish(.success)
        tally.finish(.failure)
        #expect(sink.presses.map(\.duration) == [.twoToFour])
    }

    @Test(arguments: [GateState.idle, .needsSetup])
    func slowNotificationDoesNotLengthenDuration(state: GateState) async {
        let sink = Sink()
        let clock = Clock()
        _ = await OpenGateFlow().run(
            currentState: state,
            gateName: nil,
            isReachable: true,
            open: { .succeeded(at: clock.now) },
            snapshot: WidgetSnapshotStore(defaults: UserDefaults(suiteName: "press-\(UUID().uuidString)")!),
            reloadTimelines: {},
            // Never wins against the notification below.
            sleep: { _ in try await Task.sleep(for: .seconds(5)) },
            now: { clock.now },
            pressStartedAt: clock.now,
            onFinished: { _ in clock.advance(30) },
            press: OpenPressTally(
                source: .widget, startedAt: clock.now, now: { clock.now }, report: sink.report
            )
        )
        #expect(sink.presses.map(\.duration) == [TelemetryDurationBucket(seconds: 0)])
    }

    @Test func successAfterRetryInsideOneSend() async {
        let sink = Sink()
        let gate = ScriptedGate([[.httpFailure(status: 500), .success(status: 202)]])
        await makeController(gate, sink: sink).openGate(source: .macHotkey)
        #expect(sink.presses.map(\.attempts) == [.two])
        #expect(sink.presses.map(\.outcome) == [.success])
    }

    @Test func flowRetryIsOnePress() async {
        let sink = Sink()
        let gate = ScriptedGate([[.httpFailure(status: 500)], [.success(status: 202)]])
        await runFlow(makeController(gate, sink: sink), sink: sink)
        #expect(sink.presses.count == 1)
        #expect(sink.presses.first?.attempts == .two)
        #expect(sink.presses.first?.outcome == .success)
        #expect(sink.presses.first?.source == .widget)
    }

    @Test func failureCarriesTheFinalCategory() async {
        let sink = Sink()
        let gate = ScriptedGate([[.httpFailure(status: 500), .httpFailure(status: 404)]])
        await makeController(gate, sink: sink).openGate(source: .macMenu)
        #expect(sink.presses.map(\.outcome) == [.failure])
        #expect(sink.presses.map(\.errorCategory) == [.http4xx])
        #expect(sink.presses.map(\.attempts) == [.two])
    }

    @Test func offlineQueueExpiryBeforeAnyRequest() async {
        let sink = Sink()
        let controller = makeController(ScriptedGate([]), sink: sink, reachability: Offline())
        controller.requestOpen(source: .appButton)
        controller.requestOpen(source: .appButton)
        await waitUntil { !sink.presses.isEmpty }
        #expect(sink.presses.count == 1)
        #expect(sink.presses.first?.errorCategory == .offline)
        #expect(sink.presses.first?.attempts == .zero)
        #expect(sink.presses.first?.network == .cellular)
    }

    @Test func queuedPressOpensWhenTheNetworkReturns() async {
        let sink = Sink()
        let network = Offline()
        let controller = makeController(
            ScriptedGate([]), sink: sink, reachability: network, queueExpires: false
        )
        controller.requestOpen(source: .appButton)
        #expect(controller.state == .queued)
        #expect(sink.presses.isEmpty)
        network.comeOnline()
        await waitUntil { !sink.presses.isEmpty }
        #expect(sink.presses.map(\.outcome) == [.success])
        #expect(sink.presses.map(\.source) == [.appButton])
    }

    @Test func signOutWhileQueuedIsCancelled() async {
        let sink = Sink()
        let network = Offline()
        let controller = makeController(
            ScriptedGate([]), sink: sink, reachability: network, queueExpires: false
        )
        controller.requestOpen(source: .appButton)
        #expect(controller.state == .queued)
        controller.signOut()
        network.comeOnline()
        for _ in 0..<100 { await Task.yield() }
        #expect(sink.presses.map(\.outcome) == [.cancelled])
    }

    /// The press is already past its deadline, so no attempt is made.
    @Test func flowDeadlineIsATimeoutFailure() async {
        let sink = Sink()
        let now = Date(timeIntervalSince1970: 100)
        let outcome = await OpenGateFlow().run(
            currentState: .idle,
            gateName: nil,
            isReachable: true,
            open: { .succeeded(at: now) },
            snapshot: WidgetSnapshotStore(defaults: UserDefaults(suiteName: "press-\(UUID().uuidString)")!),
            reloadTimelines: {},
            sleep: { _ in },
            now: { now },
            pressStartedAt: now.addingTimeInterval(-60),
            press: OpenPressTally(source: .widget, report: sink.report)
        )
        #expect(outcome == .timedOut)
        #expect(sink.presses.map(\.outcome) == [.failure])
        #expect(sink.presses.map(\.errorCategory) == [.timeout])
        #expect(sink.presses.map(\.attempts) == [.zero])
    }

    /// Signing out cancels the open's task, but the press reports what the
    /// open itself then did: never `.cancelled`.
    @Test(arguments: [
        (OpenAttemptOutcome.success(status: 202), TelemetryOutcome.success),
        (.httpFailure(status: 500), .failure),
        (.transportFailure(urlErrorCode: NSURLErrorCancelled), .failure),
    ])
    func signOutDuringAnOpenReportsTheOpensResult(result: OpenAttemptOutcome, expected: TelemetryOutcome) async {
        let sink = Sink()
        let gate = ScriptedGate([[result]], hold: true)
        let controller = makeController(gate, sink: sink)
        let open = Task { await controller.openGate(source: .macMenu) }
        await waitUntil { gate.isHeld }
        controller.signOut()
        #expect(sink.presses.isEmpty)
        gate.releaseOpen()
        await open.value
        #expect(sink.presses.map(\.outcome) == [expected])
    }

    @Test func offlineFlowBeforeAnyRequest() async {
        let sink = Sink()
        await runFlow(makeController(ScriptedGate([]), sink: sink), sink: sink, reachable: false)
        #expect(sink.presses.map(\.errorCategory) == [.offline])
        #expect(sink.presses.map(\.attempts) == [.zero])
    }

    @Test func signedOut() async {
        let sink = Sink()
        let controller = makeController(
            ScriptedGate([]), sink: sink, token: Token(error: TokenManagerError.notConfigured)
        )
        await controller.openGate(source: .macMenu)
        await runFlow(controller, sink: sink, state: .needsSetup)
        // A Mac click or hotkey while setup is needed only opens Settings and
        // never reaches the controller, so these two are the only records.
        #expect(sink.presses.map(\.errorCategory) == [.auth, .auth])
        #expect(sink.presses.map(\.attempts) == [.zero, .zero])
    }

    @Test func joinedPressRecordsNothing() async {
        let sink = Sink()
        let gate = ScriptedGate([], hold: true)
        let controller = makeController(gate, sink: sink)
        let first = Task { await controller.openGate(source: .macMenu) }
        await waitUntil { gate.isHeld }
        var joining = 0
        let second = Task {
            joining += 1
            await controller.openGate(source: .macHotkey)
        }
        let flow = Task { await runFlow(controller, sink: sink, willOpen: { joining += 1 }) }
        controller.requestOpen(source: .appButton)
        await waitUntil { joining == 2 }
        gate.releaseOpen()
        await first.value
        await second.value
        await flow.value
        #expect(sink.presses.map(\.source) == [.macMenu])
    }

    @Test(arguments: TelemetryOpenSource.allCases)
    func sourceArrivesAsPassed(source: TelemetryOpenSource) async {
        let sink = Sink()
        await makeController(ScriptedGate([]), sink: sink).openGate(source: source)
        #expect(sink.presses.map(\.signal.parameters["source"]) == [source.rawValue])
    }
}

@Suite struct OpenPressQueueTests {
    private final class SignalSink: TelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TelemetrySignal] = []
        var signals: [TelemetrySignal] { lock.withLock { items } }
        func send(_ signal: TelemetrySignal) { lock.withLock { items.append(signal) } }
    }

    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("press-queue-\(UUID().uuidString).jsonl")

    private func press(_ source: TelemetryOpenSource = .widget, attempts: TelemetryCountBucket = .one) -> FinishedOpenPress {
        FinishedOpenPress(
            source: source, outcome: .success, errorCategory: .none,
            attempts: attempts, duration: .oneToTwo, network: .wifi
        )
    }

    private func drain(_ queue: OpenPressQueue, isOptedIn: Bool = true) -> [TelemetrySignal] {
        let sink = SignalSink()
        queue.drain(into: TelemetryRecorder(sink: sink, isEnabled: { true }), isOptedIn: isOptedIn)
        return sink.signals
    }

    @Test func keepsOrderAndEmptiesOnDrain() {
        let queue = OpenPressQueue(fileURL: url)
        queue.append(press(.widget))
        queue.append(press(.shortcut))
        #expect(drain(queue) == [press(.widget).signal, press(.shortcut).signal])
        #expect(drain(queue).isEmpty)
    }

    @Test func capsAtFiftyDroppingTheOldest() {
        let queue = OpenPressQueue(fileURL: url)
        queue.append(press(.macMenu))
        for _ in 0..<50 { queue.append(press()) }
        let signals = drain(queue)
        #expect(signals.count == 50)
        #expect(signals.allSatisfy { $0.parameters["source"] == "widget" })
    }

    @Test func corruptFileCountsAsEmptyAndRecovers() throws {
        try Data([0xFF, 0x00, 0x7B, 0x0A, 0x5B]).write(to: url)
        let queue = OpenPressQueue(fileURL: url)
        #expect(drain(queue).isEmpty)
        try Data("garbage".utf8).write(to: url)
        queue.append(press())
        #expect(drain(queue) == [press().signal])
    }

    @Test func rejectsValuesOutsideTheClosedEnums() throws {
        var fields = press().signal.parameters
        fields["source"] = "someone@example.com"
        var extra = press().signal.parameters
        extra["gateName"] = "Front gate"
        var lines = Data()
        for object in [fields, extra] {
            lines.append(try JSONEncoder().encode(object))
            lines.append(0x0A)
        }
        try lines.write(to: url)
        // The tampered value drops its line; an unknown key is not carried over.
        #expect(drain(OpenPressQueue(fileURL: url)) == [press().signal])
    }

    @Test func contendedAppendDropsTheEntryWithoutWaiting() async {
        let queue = OpenPressQueue(fileURL: url)
        queue.append(press(.widget))
        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        #expect(flock(fd, LOCK_EX) == 0)
        let returned = DispatchSemaphore(value: 0)
        let late = press(.shortcut)
        // A dedicated thread, not a GCD queue: under load a queued block may
        // not start for seconds, which says nothing about `append`.
        Thread {
            queue.append(late)
            returned.signal()
        }.start()
        // A blocking append cannot return while the lock is held, so any
        // finite bound catches it; 30s only absorbs a loaded machine.
        let result = await offPool { returned.wait(timeout: .now() + 30) }
        #expect(result == .success)
        flock(fd, LOCK_UN)
        close(fd)
        #expect(drain(queue) == [press(.widget).signal])
    }

    @Test func optedOutDiscardsWithoutSending() {
        let queue = OpenPressQueue(fileURL: url)
        queue.append(press())
        #expect(drain(queue, isOptedIn: false).isEmpty)
        #expect(drain(queue, isOptedIn: true).isEmpty)
    }
}
