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
