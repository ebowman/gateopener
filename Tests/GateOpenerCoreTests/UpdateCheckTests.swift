import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `UpdateCheckRunner`, `AvailableUpdateStore` and the DEBUG
/// manifest URL override. Reuses `StubURLProtocol` as `UpdateFetcherTests`
/// does.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct UpdateCheckTests {
    private let checkTime = Date(timeIntervalSince1970: 1_000_000)
    private let earlier = Date(timeIntervalSince1970: 500_000)

    private func makeSettings() -> AppSettings {
        let suite = "UpdateCheckTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppSettings(defaults: defaults)
    }

    private func manifest(_ version: String) -> UpdateManifest {
        UpdateManifest(latestVersion: version, notes: "n", dmgURL: "https://github.com/x/App.dmg", dmgSHA256: "abc")
    }

    private func makeRunner(status: Int, version: String, settings: AppSettings, gate: DispatchSemaphore? = nil) throws -> UpdateCheckRunner {
        let runId = UUID().uuidString
        let session = makeStubbedSession(runId: runId)
        StubURLProtocol.addHandler(
            runId: runId,
            pathSuffix: "/appcast.json",
            stub: .init(status: status, body: try JSONEncoder().encode(manifest(version)), gate: gate)
        )
        let time = checkTime
        return UpdateCheckRunner(settings: settings, store: AvailableUpdateStore(), session: session, now: { time })
    }

    private final class Signals: TelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [TelemetrySignal] = []
        func send(_ signal: TelemetrySignal) { lock.withLock { stored.append(signal) } }
        var all: [TelemetrySignal] { lock.withLock { stored } }
    }

    private func attachSink(_ runner: UpdateCheckRunner) -> Signals {
        let sink = Signals()
        runner.telemetryRecorder = TelemetryRecorder(sink: sink, isEnabled: { true })
        return sink
    }

    @Test(arguments: [(200, "9.9.9", TelemetryUpdateOutcome.available), (200, "1.0.0", .upToDate), (500, "1.0.0", .failed)])
    func automaticCheckRecordsOnce(status: Int, version: String, expected: TelemetryUpdateOutcome) async throws {
        let runner = try makeRunner(status: status, version: version, settings: makeSettings())
        let sink = attachSink(runner)

        _ = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(sink.all == [.updateCheck(trigger: .automatic, outcome: expected)])
    }

    @Test func manualCheckRecordsOnce() async throws {
        let runner = try makeRunner(status: 200, version: "1.0.0", settings: makeSettings())
        let sink = attachSink(runner)

        await withCheckedContinuation { continuation in
            _ = runner.startManualCheck(currentVersion: "1.0.0") { _ in continuation.resume() }
        }

        #expect(sink.all == [.updateCheck(trigger: .manual, outcome: .upToDate)])
    }

    @Test func busyChecksRecordSkipped() async throws {
        let runner = try makeRunner(status: 200, version: "1.0.0", settings: makeSettings())
        let sink = attachSink(runner)
        #expect(runner.begin())

        _ = await runner.checkSilently(currentVersion: "1.0.0")
        #expect(!runner.startManualCheck(currentVersion: "1.0.0") { _ in })

        #expect(sink.all == [
            .updateCheck(trigger: .automatic, outcome: .skipped),
            .updateCheck(trigger: .manual, outcome: .skipped),
        ])
    }

    @Test func adoptedSilentCheckIsRecordedOnce() async throws {
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "1.0.0", settings: makeSettings(), gate: gate)
        let sink = attachSink(runner)

        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy { await Task.yield() }
        await withCheckedContinuation { continuation in
            #expect(runner.startManualCheck(currentVersion: "1.0.0") { _ in continuation.resume() })
            gate.signal()
        }
        _ = await silent.value

        #expect(sink.all == [.updateCheck(trigger: .automatic, outcome: .upToDate)])
    }

    @Test func newerVersionSetsStoreAndDate() async throws {
        let settings = makeSettings()
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings)

        let outcome = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(outcome == .updateAvailable(manifest("9.9.9")))
        #expect(runner.store.manifest == manifest("9.9.9"))
        #expect(settings.lastUpdateCheckDate == checkTime)
        #expect(!runner.isBusy)
    }

    @Test func upToDateClearsStoreAndSetsDate() async throws {
        let settings = makeSettings()
        let runner = try makeRunner(status: 200, version: "1.0.0", settings: settings)
        runner.store.record(.updateAvailable(manifest("9.9.9")))

        let outcome = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(outcome == .upToDate)
        #expect(runner.store.manifest == nil)
        #expect(settings.lastUpdateCheckDate == checkTime)
    }

    @Test func failureLeavesStoreAndDateUnchanged() async throws {
        let settings = makeSettings()
        settings.lastUpdateCheckDate = earlier
        let runner = try makeRunner(status: 500, version: "9.9.9", settings: settings)
        runner.store.record(.updateAvailable(manifest("2.0.0")))

        let outcome = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(outcome == .failed("Update server returned an unexpected response (status 500)."))
        #expect(runner.store.manifest == manifest("2.0.0"))
        #expect(settings.lastUpdateCheckDate == earlier)
        #expect(!runner.isBusy)
    }

    @Test func busyRunnerDoesNotFetch() async throws {
        let settings = makeSettings()
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings)
        #expect(runner.begin())
        #expect(!runner.begin())

        let outcome = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(outcome == .skippedBusy)
        #expect(runner.store.manifest == nil)
        #expect(settings.lastUpdateCheckDate == nil)
        #expect(runner.isBusy)

        runner.end()
        #expect(runner.begin())
    }

    @Test func manualCheckDuringSilentCheckPresentsThatResult() async throws {
        let settings = makeSettings()
        // Holds the response, so the silent check is still in flight when the
        // manual check is requested.
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings, gate: gate)
        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }

        let (presented, continuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        // A different current version: a second fetch would report `.upToDate`.
        #expect(runner.startManualCheck(currentVersion: "9.9.9") { outcome in
            continuation.yield(outcome)
            for await _ in release { break }
            continuation.finish()
        })
        #expect(!runner.startManualCheck(currentVersion: "1.0.0") { _ in Issue.record("second manual check ran") })

        gate.signal()

        #expect(await silent.value == .updateAvailable(manifest("9.9.9")))
        var iterator = presented.makeAsyncIterator()
        #expect(await iterator.next() == .updateAvailable(manifest("9.9.9")))

        // The slot passed to the manual check: nothing else may start while
        // its result is on screen.
        #expect(runner.isBusy)
        #expect(await runner.checkSilently(currentVersion: "1.0.0") == .skippedBusy)

        releaseContinuation.yield()
        #expect(await iterator.next() == nil)
        while runner.isBusy && !Task.isCancelled { await Task.yield() }
        #expect(runner.begin())
    }

    @Test func handoverLeavesNoStateForLaterChecks() async throws {
        let settings = makeSettings()
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings, gate: gate)
        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }
        let (adopted, adoptedContinuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        #expect(runner.startManualCheck(currentVersion: "1.0.0") { adoptedContinuation.yield($0) })
        // One signal for each of the three possible fetches.
        for _ in 0..<3 { gate.signal() }
        _ = await silent.value
        var adoptedIterator = adopted.makeAsyncIterator()
        #expect(await adoptedIterator.next() == .updateAvailable(manifest("9.9.9")))
        while runner.isBusy && !Task.isCancelled { await Task.yield() }

        // The next silent check releases the slot again.
        #expect(await runner.checkSilently(currentVersion: "1.0.0") == .updateAvailable(manifest("9.9.9")))
        #expect(!runner.isBusy)

        // A later manual check fetches afresh. A stale result would still say
        // that an update is available, and would not set the date.
        settings.lastUpdateCheckDate = nil
        let (fresh, freshContinuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        try #require(runner.startManualCheck(currentVersion: "9.9.9") { freshContinuation.yield($0) })
        var freshIterator = fresh.makeAsyncIterator()
        #expect(await freshIterator.next() == .upToDate)
        #expect(settings.lastUpdateCheckDate == checkTime)
    }

    @Test func promptWhenIdlePresentsGivenManifestWithoutFetching() async throws {
        let settings = makeSettings()
        let runner = try makeRunner(status: 500, version: "9.9.9", settings: settings)
        let (presented, continuation) = AsyncStream<UpdateCheckOutcome>.makeStream()

        #expect(runner.startInstallPrompt(manifest: manifest("2.0.0")) { continuation.yield($0) })
        #expect(runner.isBusy)

        var iterator = presented.makeAsyncIterator()
        #expect(await iterator.next() == .updateAvailable(manifest("2.0.0")))
        while runner.isBusy && !Task.isCancelled { await Task.yield() }
        #expect(settings.lastUpdateCheckDate == nil)
    }

    @Test(arguments: [
        (200, "9.9.9", "1.0.0"),  // the silent check finds a newer manifest
        (500, "9.9.9", "1.0.0"),  // it fails: the clicked manifest stands
        (200, "9.9.9", "9.9.9"),  // it is up to date and clears the store
    ])
    func promptDuringSilentCheckWaitsForIt(status: Int, served: String, current: String) async throws {
        let settings = makeSettings()
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: status, version: served, settings: settings, gate: gate)
        runner.store.record(.updateAvailable(manifest("2.0.0")))
        let silent = Task { await runner.checkSilently(currentVersion: current) }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }

        let (presented, continuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        #expect(runner.startInstallPrompt(manifest: manifest("2.0.0")) { outcome in
            continuation.yield(outcome)
            for await _ in release { break }
            continuation.finish()
        })
        // Only one request can adopt the check.
        #expect(!runner.startInstallPrompt(manifest: manifest("2.0.0")) { _ in Issue.record("second prompt ran") })
        #expect(!runner.startManualCheck(currentVersion: current) { _ in Issue.record("manual check ran") })

        gate.signal()
        _ = await silent.value

        let expected: UpdateCheckOutcome = if status != 200 {
            .updateAvailable(manifest("2.0.0"))
        } else if served == current {
            .upToDate
        } else {
            .updateAvailable(manifest(served))
        }
        var iterator = presented.makeAsyncIterator()
        #expect(await iterator.next() == expected)
        #expect(runner.isBusy)

        releaseContinuation.yield()
        #expect(await iterator.next() == nil)
        while runner.isBusy && !Task.isCancelled { await Task.yield() }
        #expect(runner.begin())
    }

    @Test func promptIsRefusedWhilePromptHoldsSlot() throws {
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: makeSettings())
        #expect(runner.begin())

        #expect(!runner.startInstallPrompt(manifest: manifest("2.0.0")) { _ in Issue.record("prompt ran") })
    }

    @Test func promptHandoverLeavesNoStateForLaterChecks() async throws {
        let settings = makeSettings()
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings, gate: gate)
        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }
        let (adopted, adoptedContinuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        #expect(runner.startInstallPrompt(manifest: manifest("2.0.0")) { adoptedContinuation.yield($0) })
        // One signal for each of the three possible fetches.
        for _ in 0..<3 { gate.signal() }
        _ = await silent.value
        var adoptedIterator = adopted.makeAsyncIterator()
        #expect(await adoptedIterator.next() == .updateAvailable(manifest("9.9.9")))
        while runner.isBusy && !Task.isCancelled { await Task.yield() }

        // The next silent check releases the slot again.
        #expect(await runner.checkSilently(currentVersion: "1.0.0") == .updateAvailable(manifest("9.9.9")))
        #expect(!runner.isBusy)

        // A later manual check fetches afresh.
        settings.lastUpdateCheckDate = nil
        let (fresh, freshContinuation) = AsyncStream<UpdateCheckOutcome>.makeStream()
        try #require(runner.startManualCheck(currentVersion: "9.9.9") { freshContinuation.yield($0) })
        var freshIterator = fresh.makeAsyncIterator()
        #expect(await freshIterator.next() == .upToDate)
        #expect(settings.lastUpdateCheckDate == checkTime)
    }

    @Test(arguments: [true, false])
    func adoptedSilentCheckIsNotNotified(manual: Bool) async throws {
        let settings = makeSettings()
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings, gate: gate)
        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }
        if manual {
            #expect(runner.startManualCheck(currentVersion: "1.0.0") { _ in })
        } else {
            #expect(runner.startInstallPrompt(manifest: manifest("2.0.0")) { _ in })
        }
        gate.signal()
        _ = await silent.value

        #expect(settings.lastNotifiedUpdateVersion == "9.9.9")
        await UpdateAnnouncement.notifyIfNeeded(manifest("9.9.9"), settings: settings) { _ in
            Issue.record("notification posted")
            return true
        }
    }

    @Test func adoptedSilentCheckNeverLowersTheNotifiedVersion() async throws {
        let settings = makeSettings()
        settings.lastNotifiedUpdateVersion = "10.0.0"
        let gate = DispatchSemaphore(value: 0)
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings, gate: gate)
        let silent = Task { await runner.checkSilently(currentVersion: "1.0.0") }
        while !runner.isBusy && !Task.isCancelled { await Task.yield() }
        #expect(runner.startManualCheck(currentVersion: "1.0.0") { _ in })
        gate.signal()

        #expect(await silent.value == .updateAvailable(manifest("9.9.9")))
        #expect(settings.lastNotifiedUpdateVersion == "10.0.0")
    }

    /// The launch check after a relaunch finds the same version again.
    @Test func versionNotifiedBeforeRelaunchIsNotNotifiedAgain() async throws {
        let settings = makeSettings()
        settings.lastNotifiedUpdateVersion = "9.9.9"
        settings.lastUpdateCheckDate = checkTime
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings)

        _ = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(runner.store.manifest == manifest("9.9.9"))
        await UpdateAnnouncement.notifyIfNeeded(manifest("9.9.9"), settings: settings) { _ in
            Issue.record("notification posted")
            return true
        }
    }

    @Test func lastCheckedText() {
        let locale = Locale(identifier: "en_GB")
        let utc = TimeZone(identifier: "UTC")!
        func text(_ date: Date?) -> String {
            UpdateAnnouncement.lastCheckedText(date, locale: locale, timeZone: utc)
        }
        #expect(text(nil) == "Last checked: never")
        #expect(text(Date(timeIntervalSince1970: 1_700_000_000)) == "Last checked: 14/11/2023, 22:13")
    }

    @Test func unadoptedSilentCheckIsLeftToBeNotified() async throws {
        let settings = makeSettings()
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: settings)

        _ = await runner.checkSilently(currentVersion: "1.0.0")

        #expect(settings.lastNotifiedUpdateVersion == nil)
    }

    @Test func promptOutcomePrefersNewestKnownManifest() {
        let requested = manifest("2.0.0")
        let newer = manifest("3.0.0")
        func outcome(_ silent: UpdateCheckOutcome, _ known: UpdateManifest?) -> UpdateCheckOutcome {
            UpdateCheckRunner.promptOutcome(requested: requested, silent: silent, known: known)
        }
        #expect(outcome(.updateAvailable(newer), newer) == .updateAvailable(newer))
        #expect(outcome(.failed("x"), newer) == .updateAvailable(newer))
        #expect(outcome(.failed("x"), nil) == .updateAvailable(requested))
        #expect(outcome(.upToDate, nil) == .upToDate)
    }

    @Test func menuItemTitleFollowsStore() {
        let store = AvailableUpdateStore()
        func title() -> String { UpdateAnnouncement.menuItemTitle(available: store.manifest) }
        #expect(title() == "Check for Updates…")
        store.record(.updateAvailable(manifest("2.0.0")))
        #expect(title() == "Update Available: 2.0.0…")
        let long = "123456789012345678.123456789012345678.1.2"
        store.record(.updateAvailable(manifest(long)))
        #expect(title() == "Update Available: \(long)…")
        store.record(.upToDate)
        #expect(title() == "Check for Updates…")
    }

    @Test func notifiesOncePerVersion() async {
        let settings = makeSettings()
        var posted: [String] = []
        func notify(_ version: String, delivered: Bool) async {
            await UpdateAnnouncement.notifyIfNeeded(manifest(version), settings: settings) {
                posted.append($0.latestVersion)
                return delivered
            }
        }

        // Not delivered (no permission): not recorded, so tried again.
        await notify("2.0.0", delivered: false)
        #expect(settings.lastNotifiedUpdateVersion == nil)
        await notify("2.0.0", delivered: true)
        #expect(settings.lastNotifiedUpdateVersion == "2.0.0")
        await notify("2.0.0", delivered: true)
        await notify("1.9.0", delivered: true)
        await notify("2.1.0", delivered: true)

        #expect(posted == ["2.0.0", "2.0.0", "2.1.0"])
        #expect(settings.lastNotifiedUpdateVersion == "2.1.0")
    }

    @Test func manualCheckWhenIdleFetchesAndReleasesSlot() async throws {
        let runner = try makeRunner(status: 500, version: "9.9.9", settings: makeSettings())
        let (presented, continuation) = AsyncStream<UpdateCheckOutcome>.makeStream()

        #expect(runner.startManualCheck(currentVersion: "1.0.0") { continuation.yield($0) })

        var iterator = presented.makeAsyncIterator()
        #expect(await iterator.next() == .failed("Update server returned an unexpected response (status 500)."))
        while runner.isBusy && !Task.isCancelled { await Task.yield() }
    }

    @Test func manualCheckIsRefusedWhilePromptHoldsSlot() throws {
        let runner = try makeRunner(status: 200, version: "9.9.9", settings: makeSettings())
        #expect(runner.begin())

        #expect(!runner.startManualCheck(currentVersion: "1.0.0") { _ in Issue.record("manual check ran") })
    }

    @Test func storeNotifiesOnlyOnChange() {
        let store = AvailableUpdateStore()
        var changes: [UpdateManifest?] = []
        store.onChange = { changes.append($0) }

        store.record(.upToDate)
        store.record(.updateAvailable(manifest("2.0.0")))
        store.record(.updateAvailable(manifest("2.0.0")))
        store.record(.failed("x"))
        store.record(.skippedBusy)
        store.record(.upToDate)

        #expect(changes == [manifest("2.0.0"), nil])
    }

    #if DEBUG
    @Test func environmentOverridesManifestURLInDebug() {
        let override = "http://127.0.0.1:8000/appcast.json"
        #expect(UpdateFetcher.resolveManifestURLString(environment: ["GATEOPENER_UPDATE_MANIFEST_URL": override]) == override)
        #expect(UpdateFetcher.resolveManifestURLString(environment: ["GATEOPENER_UPDATE_MANIFEST_URL": ""]) == UpdateFetcher.manifestURLString)
        #expect(UpdateFetcher.resolveManifestURLString(environment: [:]) == UpdateFetcher.manifestURLString)
    }
    #endif
}
