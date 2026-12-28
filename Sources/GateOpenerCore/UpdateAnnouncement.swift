import Foundation

/// How an available update is surfaced: the status menu item's title and the
/// once-per-version notification.
public enum UpdateAnnouncement {
    /// Title of the status menu's update item, given the known available
    /// update, if any.
    public static func menuItemTitle(available: UpdateManifest?) -> String {
        guard let available else { return "Check for Updates…" }
        return "Update Available: \(available.latestVersion)…"
    }

    /// The Settings window's line under the automatic-check toggle.
    public static func lastCheckedText(
        _ date: Date?,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        guard let date else { return "Last checked: never" }
        var style = Date.FormatStyle(date: .numeric, time: .shortened)
        style.locale = locale
        style.timeZone = timeZone
        return "Last checked: \(date.formatted(style))"
    }

    public static func notificationTitle(version: String) -> String {
        "GateOpener \(version) is available"
    }

    public static let notificationBody = "Choose Update Available from the GateOpener menu to install."

    /// Calls `post` if `manifest`'s version has not been notified yet, and
    /// records the version only if `post` reports that it was delivered, so
    /// a skipped notification is tried again after a later check.
    @MainActor
    public static func notifyIfNeeded(
        _ manifest: UpdateManifest,
        settings: AppSettings,
        post: @MainActor (UpdateManifest) async -> Bool
    ) async {
        guard UpdateSchedulePolicy.shouldNotify(
            availableVersion: manifest.latestVersion,
            lastNotifiedVersion: settings.lastNotifiedUpdateVersion
        ) else { return }
        if await post(manifest) {
            settings.lastNotifiedUpdateVersion = manifest.latestVersion
        }
    }
}
