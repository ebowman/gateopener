import Foundation

/// Pure decisions for automatic update checking: when to check, and whether
/// a found version is worth notifying about. Holds no timers and does no
/// networking; the caller supplies the clock and the persisted state.
public enum UpdateSchedulePolicy {
    /// Minimum time between two automatic checks.
    public static let defaultInterval: TimeInterval = 24 * 60 * 60
    /// Delay after launch before the first check is considered.
    public static let initialDelay: TimeInterval = 60
    /// How often a running app re-evaluates `shouldCheck`.
    public static let recheckTick: TimeInterval = 60 * 60

    /// Whether this process may schedule automatic checks at all: only a
    /// bundled app, and not in a mock, self-test or verification mode.
    public static func allowsAutomaticChecks(
        bundleIdentifier: String?,
        environment: [String: String]
    ) -> Bool {
        let excludedModes = ["GATEOPENER_MOCK", "GATEOPENER_MOCK_SELFTEST", "GATEOPENER_VERIFY_DOOR_VIDEO"]
        return bundleIdentifier != nil && !excludedModes.contains { environment[$0] == "1" }
    }

    /// Whether an automatic update check is due.
    ///
    /// `isFirstEvaluationAfterLaunch` is always due when `enabled`: the known
    /// available update is held only in memory, so a relaunch has to check
    /// again to show it.
    ///
    /// A `lastCheck` in the future means the clock was moved back; that
    /// counts as due, so checks are not suppressed until the clock catches
    /// up. An `interval` of zero or less is always due when `enabled`.
    public static func shouldCheck(
        now: Date,
        lastCheck: Date?,
        enabled: Bool,
        interval: TimeInterval,
        isFirstEvaluationAfterLaunch: Bool = false
    ) -> Bool {
        guard enabled else { return false }
        if isFirstEvaluationAfterLaunch { return true }
        guard interval > 0, let lastCheck else { return true }
        return lastCheck > now || now.timeIntervalSince(lastCheck) >= interval
    }

    /// Whether the user should be notified about `availableVersion`.
    ///
    /// True when nothing was notified before, or when `availableVersion` is
    /// strictly newer than `lastNotifiedVersion`. If either string is not a
    /// `SemanticVersion`, true only when the two strings differ.
    public static func shouldNotify(
        availableVersion: String,
        lastNotifiedVersion: String?
    ) -> Bool {
        guard let lastNotifiedVersion else { return true }
        guard let available = SemanticVersion(availableVersion),
              let lastNotified = SemanticVersion(lastNotifiedVersion) else {
            return availableVersion != lastNotifiedVersion
        }
        return available > lastNotified
    }
}
