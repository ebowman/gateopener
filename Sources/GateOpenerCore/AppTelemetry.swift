// Decisions about which app events become telemetry signals.

extension TelemetryRecorder {
    /// Records `settings.changed` only if the value really changed.
    public func recordSettingChange(_ setting: TelemetrySetting, from old: Bool, to new: Bool) {
        guard old != new else { return }
        record(.settingsChanged(setting: setting, value: new ? .on : .off))
    }

    /// Records the global hotkey being set (`on`) or cleared (`off`). Nothing
    /// is recorded if the chord in effect stays the same, so `.unset` and the
    /// default chord chosen explicitly count as equal. The chord is not sent.
    public func recordShortcutChange(from old: ShortcutPreference, to new: ShortcutPreference) {
        let chord = Self.effectiveChord(new)
        guard Self.effectiveChord(old) != chord else { return }
        record(.settingsChanged(setting: .globalHotkey, value: chord == nil ? .off : .on))
    }

    private static func effectiveChord(_ preference: ShortcutPreference) -> KeyboardShortcut? {
        switch preference {
        case .unset: return .defaultChord
        case .disabled: return nil
        case .custom(let chord): return chord
        }
    }

    /// Call once per launch. Records `update.install` = `installed` if the
    /// version differs from the one last launched, and remembers `version`.
    public func recordLaunch(version: String, settings: AppSettings) {
        guard !version.isEmpty else { return }
        if Self.isNewlyInstalled(previousVersion: settings.lastLaunchedVersion, currentVersion: version) {
            record(.updateInstall(outcome: .installed))
        }
        settings.lastLaunchedVersion = version
    }

    /// False on the first ever launch and when the version is unchanged. A
    /// downgrade is an install too.
    static func isNewlyInstalled(previousVersion: String?, currentVersion: String) -> Bool {
        guard let previousVersion, !currentVersion.isEmpty else { return false }
        return previousVersion != currentVersion
    }
}
