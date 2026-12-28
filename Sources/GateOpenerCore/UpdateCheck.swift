import Foundation

/// The result of one update check, as seen by the app. A check never throws:
/// every failure is `.failed` with a user-presentable message.
public enum UpdateCheckOutcome: Equatable, Sendable {
    case upToDate
    case updateAvailable(UpdateManifest)
    case failed(String)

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

    /// `.updateAvailable` sets, `.upToDate` clears, `.failed` leaves the
    /// store as it was.
    public func record(_ outcome: UpdateCheckOutcome) {
        switch outcome {
        case .updateAvailable(let available):
            manifest = available
        case .upToDate:
            manifest = nil
        case .failed:
            break
        }
    }
}

/// Runs update checks, records their results, and allows only one check or
/// install prompt at a time. Shows no UI.
@MainActor
public final class UpdateCheckRunner {
    public static let busyMessage = "An update check is already in progress."

    public let store: AvailableUpdateStore
    private let settings: AppSettings
    private let session: URLSession
    private let now: () -> Date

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

    /// Returns `.failed(busyMessage)` immediately, without fetching, if
    /// another check or prompt is in progress.
    public func checkSilently(currentVersion: String) async -> UpdateCheckOutcome {
        guard begin() else { return .failed(Self.busyMessage) }
        defer { end() }
        return await fetchAndRecord(currentVersion: currentVersion)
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
