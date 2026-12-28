import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `UpdateCheckRunner`, `AvailableUpdateStore` and the DEBUG
/// manifest URL override. Reuses `StubURLProtocol` as `UpdateFetcherTests`
/// does.
@MainActor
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

    private func makeRunner(status: Int, version: String, settings: AppSettings) throws -> UpdateCheckRunner {
        let runId = UUID().uuidString
        let session = makeStubbedSession(runId: runId)
        StubURLProtocol.addHandler(
            runId: runId,
            pathSuffix: "/appcast.json",
            stub: .init(status: status, body: try JSONEncoder().encode(manifest(version)))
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

        #expect(outcome == .failed(UpdateCheckRunner.busyMessage))
        #expect(runner.store.manifest == nil)
        #expect(settings.lastUpdateCheckDate == nil)
        #expect(runner.isBusy)

        runner.end()
        #expect(runner.begin())
    }

    @Test func storeNotifiesOnlyOnChange() {
        let store = AvailableUpdateStore()
        var changes: [UpdateManifest?] = []
        store.onChange = { changes.append($0) }

        store.record(.upToDate)
        store.record(.updateAvailable(manifest("2.0.0")))
        store.record(.updateAvailable(manifest("2.0.0")))
        store.record(.failed("x"))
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
