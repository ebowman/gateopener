import Foundation

/// The result of one update check, as seen by the app. A check never throws:
/// every failure is `.failed` with a user-presentable message. `.skippedBusy`
/// is not a failure: no check ran because another one, or a prompt, was
/// already in progress.
public enum UpdateCheckOutcome: Equatable, Sendable {
    case upToDate
    case updateAvailable(UpdateManifest)
    case failed(String)
    case skippedBusy

    /// The user-presentable message for a fetch or download error.
    public static func describe(_ error: Error) -> String {
        guard let fetchError = error as? UpdateFetchError else {
            return error.localizedDescription
        }
        switch fetchError {
        case .invalidManifestURL:
            return "The update manifest URL is invalid."
        case .network(let message):
            return "Network error: \(message)"
        case .badResponse(let status):
            return "Update server returned an unexpected response (status \(status))."
        case .malformedManifest:
            return "The update manifest could not be read."
        case .downloadFailed(let message):
            return "Download failed: \(message)"
        case .downloadBadResponse(let status):
            return "Update server returned an unexpected response while downloading (status \(status))."
        }
    }
}

/// Holds the latest known available update, or `nil` if none is known.
@MainActor
public final class AvailableUpdateStore {
    public private(set) var manifest: UpdateManifest? {
        didSet {
            if manifest != oldValue { onChange?(manifest) }
        }
    }

    /// Called on the main actor whenever `manifest` changes value.
    public var onChange: ((UpdateManifest?) -> Void)?

    public init() {}

    /// `.updateAvailable` sets, `.upToDate` clears, `.failed` and
    /// `.skippedBusy` leave the store as it was.
    public func record(_ outcome: UpdateCheckOutcome) {
        switch outcome {
        case .updateAvailable(let available):
            manifest = available
        case .upToDate:
            manifest = nil
        case .failed, .skippedBusy:
            break
        }
    }
}

/// Runs update checks, records their results, and allows only one check or
/// install prompt at a time. Shows no UI.
@MainActor
public final class UpdateCheckRunner {
    public let store: AvailableUpdateStore
    private let settings: AppSettings
    private let session: URLSession
    private let now: () -> Date

    /// Where each check is recorded, once. `nil` records nothing.
    public var telemetryRecorder: TelemetryRecorder?

    /// The silent check in flight, if any.
    private var silentCheck: Task<UpdateCheckOutcome, Never>?
    /// True once a user request (manual check or install prompt) is waiting
    /// on `silentCheck`. The slot then passes to that request instead of
    /// being released.
    private var userRequestAdoptedSilent = false

    /// True between a successful `begin()` and the matching `end()`.
    public private(set) var isBusy = false

    public init(
        settings: AppSettings,
        store: AvailableUpdateStore,
        session: URLSession = .shared,
        now: @escaping () -> Date = { Date() }
    ) {
        self.settings = settings
        self.store = store
        self.session = session
        self.now = now
    }

    /// Claims the single activity slot; `false` if it is already taken.
    public func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    public func end() {
        isBusy = false
    }

    /// Returns `.skippedBusy` immediately, without fetching, if another
    /// check or prompt is in progress.
    public func checkSilently(currentVersion: String) async -> UpdateCheckOutcome {
        guard begin() else {
            recordCheck(.automatic, .skippedBusy)
            return .skippedBusy
        }
        let task = Task {
            let outcome = await fetchAndRecord(currentVersion: currentVersion)
            // Recorded here only: a user request that adopts this check
            // fetches nothing and records nothing.
            recordCheck(.automatic, outcome)
            silentCheck = nil
            if userRequestAdoptedSilent {
                recordAsAnnounced(outcome)
            } else {
                end()
            }
            return outcome
        }
        silentCheck = task
        return await task.value
    }

    /// Starts a user-requested check and hands its outcome to `present`,
    /// holding the slot until `present` returns.
    ///
    /// If a silent check is in flight, waits for it and presents its outcome
    /// without fetching again. Returns `false`, starting nothing, if a prompt
    /// or another user request is already in progress.
    public func startManualCheck(
        currentVersion: String,
        present: @escaping @MainActor (UpdateCheckOutcome) async -> Void
    ) -> Bool {
        let started = startUserRequest(
            whenIdle: {
                let outcome = await self.fetchAndRecord(currentVersion: currentVersion)
                self.recordCheck(.manual, outcome)
                return outcome
            },
            afterSilent: { $0 },
            present: present
        )
        if !started {
            recordCheck(.manual, .skippedBusy)
        }
        return started
    }

    private func recordCheck(_ trigger: TelemetryUpdateTrigger, _ outcome: UpdateCheckOutcome) {
        telemetryRecorder?.record(.updateCheck(
            trigger: trigger,
            outcome: TelemetryMapping.updateOutcome(for: outcome)
        ))
    }

    /// Starts a user-requested install prompt for the already known
    /// `manifest`, holding the slot until `present` returns.
    ///
    /// When idle, presents `manifest` without fetching. If a silent check is
    /// in flight, waits for it and presents `promptOutcome(...)`. Returns
    /// `false`, starting nothing, if a prompt or another user request is
    /// already in progress.
    public func startInstallPrompt(
        manifest: UpdateManifest,
        present: @escaping @MainActor (UpdateCheckOutcome) async -> Void
    ) -> Bool {
        startUserRequest(
            whenIdle: { .updateAvailable(manifest) },
            afterSilent: { silent in
                Self.promptOutcome(requested: manifest, silent: silent, known: self.store.manifest)
            },
            present: present
        )
    }

    /// What an install prompt shows after waiting for a silent check that
    /// ended in `silent`, leaving the store holding `known`: "up to date" if
    /// the check found no update, otherwise the newest known manifest.
    nonisolated static func promptOutcome(
        requested: UpdateManifest,
        silent: UpdateCheckOutcome,
        known: UpdateManifest?
    ) -> UpdateCheckOutcome {
        if silent == .upToDate { return .upToDate }
        return .updateAvailable(known ?? requested)
    }

    /// A user request is about to show this update, so it needs no
    /// notification now or later.
    private func recordAsAnnounced(_ outcome: UpdateCheckOutcome) {
        guard case .updateAvailable(let manifest) = outcome,
              UpdateSchedulePolicy.shouldNotify(
                  availableVersion: manifest.latestVersion,
                  lastNotifiedVersion: settings.lastNotifiedUpdateVersion
              )
        else { return }
        settings.lastNotifiedUpdateVersion = manifest.latestVersion
    }

    private func startUserRequest(
        whenIdle: @escaping @MainActor () async -> UpdateCheckOutcome,
        afterSilent: @escaping @MainActor (UpdateCheckOutcome) -> UpdateCheckOutcome,
        present: @escaping @MainActor (UpdateCheckOutcome) async -> Void
    ) -> Bool {
        let adopted: Task<UpdateCheckOutcome, Never>?
        if let silentCheck {
            guard !userRequestAdoptedSilent else { return false }
            userRequestAdoptedSilent = true
            adopted = silentCheck
        } else {
            guard begin() else { return false }
            adopted = nil
        }
        Task {
            defer {
                userRequestAdoptedSilent = false
                end()
            }
            if let adopted {
                await present(afterSilent(await adopted.value))
            } else {
                await present(await whenIdle())
            }
        }
        return true
    }

    /// Fetches, updates the store, and sets `lastUpdateCheckDate` only if the
    /// manifest fetch succeeded. The caller must already hold the slot.
    public func fetchAndRecord(currentVersion: String) async -> UpdateCheckOutcome {
        let outcome: UpdateCheckOutcome
        do {
            switch try await UpdateFetcher.checkForUpdate(currentVersion: currentVersion, session: session) {
            case .upToDate:
                outcome = .upToDate
            case .updateAvailable(let manifest):
                outcome = .updateAvailable(manifest)
            }
            settings.lastUpdateCheckDate = now()
        } catch {
            outcome = .failed(UpdateCheckOutcome.describe(error))
        }
        store.record(outcome)
        return outcome
    }
}
