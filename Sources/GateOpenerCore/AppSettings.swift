import Foundation

// HARD CONSTRAINT: secrets NEVER go here. Username, password, and OAuth
// tokens live ONLY in the Keychain (see bead .3 / CredentialStore). No key
// in this file may hold a credential or token — only non-secret UI/session
// state such as the selected gate endpoint and the last discovery date.

/// Persisted, NON-SECRET configuration for GateOpener, backed by `UserDefaults`.
///
/// `GateOpenerCore` must not import SwiftUI or AppKit so it stays headlessly
/// testable (load-bearing constraint from bead .1). For that reason this type
/// is a plain class rather than `ObservableObject`/`@Observable` — it does
/// not depend on Combine or the Observation framework. A later bead's
/// `GateController` (in the app target, where SwiftUI/AppKit are already in
/// play) is expected to wrap or forward `AppSettings` for observability.
///
/// `UserDefaults` is documented by Apple as thread-safe, so this class is
/// marked `@unchecked Sendable`: all mutable state is delegated to
/// `UserDefaults` itself, and `AppSettings` holds no other mutable storage.
public final class AppSettings: @unchecked Sendable {
    private enum Keys {
        static let aptId = "ie.boboco.GateOpener.aptId"
        static let selectedEndpointId = "ie.boboco.GateOpener.selectedEndpointId"
        static let selectedEndpointName = "ie.boboco.GateOpener.selectedEndpointName"
        static let lastDiscoveryDate = "ie.boboco.GateOpener.lastDiscoveryDate"
        static let shortcutPreference = "ie.boboco.GateOpener.shortcutPreference"
        static let showOpenConfirmationOverlay = "ie.boboco.GateOpener.showOpenConfirmationOverlay"
        static let autoShowDoorVideoOnOpen = "ie.boboco.GateOpener.autoShowDoorVideoOnOpen"
        static let cachedGates = "ie.boboco.GateOpener.cachedGates"
        static let allowOpenWhileLocked = "ie.boboco.GateOpener.allowOpenWhileLocked"
        static let autoStartDoorVideoOnLaunch = "ie.boboco.GateOpener.autoStartDoorVideoOnLaunch"
        static let cachedCameraEndpointId = "ie.boboco.GateOpener.cachedCameraEndpointId"
        static let notifyOnOpenSuccess = "ie.boboco.GateOpener.notifyOnOpenSuccess"
        static let watchProvisioningAppliedAt = "ie.boboco.GateOpener.watchProvisioningAppliedAt"
        static let watchProvisioningReceived = "ie.boboco.GateOpener.watchProvisioningReceived"
        static let dismissedLastPressId = "ie.boboco.GateOpener.dismissedLastPressId"
        static let automaticUpdateChecksEnabled = "ie.boboco.GateOpener.automaticUpdateChecksEnabled"
        static let lastUpdateCheckDate = "ie.boboco.GateOpener.lastUpdateCheckDate"
        static let lastNotifiedUpdateVersion = "ie.boboco.GateOpener.lastNotifiedUpdateVersion"
        /// Deliberately NOT in `all`: signing out must not make the next
        /// launch look like a first launch.
        static let lastLaunchedVersion = "ie.boboco.GateOpener.lastLaunchedVersion"
        /// Deliberately NOT in `all`: the telemetry opt-out survives sign-out.
        static let telemetryEnabled = "ie.boboco.GateOpener.telemetryEnabled"

        /// All keys owned by `AppSettings`. Used by `reset()` so unrelated
        /// UserDefaults keys (e.g. from other parts of the app, or the test
        /// suite) are never touched.
        static let all = [
            aptId, selectedEndpointId, selectedEndpointName, lastDiscoveryDate, shortcutPreference,
            showOpenConfirmationOverlay, autoShowDoorVideoOnOpen, cachedGates, allowOpenWhileLocked,
            autoStartDoorVideoOnLaunch, cachedCameraEndpointId, notifyOnOpenSuccess,
            watchProvisioningAppliedAt, watchProvisioningReceived, dismissedLastPressId,
            automaticUpdateChecksEnabled, lastUpdateCheckDate, lastNotifiedUpdateVersion,
        ]
    }

    private let defaults: UserDefaults

    /// - Parameter defaults: The `UserDefaults` suite to persist into.
    ///   Defaults to `.standard`; tests should inject a throwaway
    ///   `UserDefaults(suiteName:)` instance so they never pollute the real
    ///   app domain.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The apartment id associated with the signed-in account.
    ///
    /// This is OPTIONAL and VESTIGIAL. Live verification against the real
    /// Comelit API (2026-08-27) showed that gate discovery works with no
    /// `aptId` parameter at all, returns an identical set of endpoints, and
    /// there is no apartment-list API to populate it from up front — the
    /// value is only ever parseable out of an `endpointId` after the fact.
    /// Nothing in this file (see `isConfigured`) may gate behavior on
    /// `aptId` being present. Do not "fix" this back to required.
    public var aptId: String? {
        get { defaults.string(forKey: Keys.aptId) }
        set { defaults.set(newValue, forKey: Keys.aptId) }
    }

    /// The id of the gate endpoint the user has chosen to open with one click.
    public var selectedEndpointId: String? {
        get { defaults.string(forKey: Keys.selectedEndpointId) }
        set { defaults.set(newValue, forKey: Keys.selectedEndpointId) }
    }

    /// The human-readable name of the selected gate endpoint, for display.
    public var selectedEndpointName: String? {
        get { defaults.string(forKey: Keys.selectedEndpointName) }
        set { defaults.set(newValue, forKey: Keys.selectedEndpointName) }
    }

    /// The timestamp of the most recent successful endpoint discovery.
    public var lastDiscoveryDate: Date? {
        get { defaults.object(forKey: Keys.lastDiscoveryDate) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastDiscoveryDate) }
    }

    /// The `issuedAt` of the last Watch provisioning message applied on this
    /// device (watch side). Guards against stale/out-of-order application
    /// contexts. NOT a secret.
    public var watchProvisioningAppliedAt: Date? {
        get { defaults.object(forKey: Keys.watchProvisioningAppliedAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.watchProvisioningAppliedAt) }
    }

    /// Whether this watch has applied a provisioning payload from the iPhone,
    /// which carries the usage-data opt-out; until then nothing is reported.
    /// Cleared by a sign-out from the phone and by `reset()`.
    public var watchProvisioningReceived: Bool {
        get { defaults.bool(forKey: Keys.watchProvisioningReceived) }
        set { defaults.set(newValue, forKey: Keys.watchProvisioningReceived) }
    }

    /// The app version at the previous launch (Mac), used to notice that a new
    /// version was installed. Survives sign-out.
    public var lastLaunchedVersion: String? {
        get { defaults.string(forKey: Keys.lastLaunchedVersion) }
        set { defaults.set(newValue, forKey: Keys.lastLaunchedVersion) }
    }

    /// The `pressId` of the last-press banner (bead gateopener-pi0.3) the user
    /// dismissed; the banner stays hidden until a NEWER press appears.
    public var dismissedLastPressId: UUID? {
        get { defaults.string(forKey: Keys.dismissedLastPressId).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Keys.dismissedLastPressId) }
    }

    /// The user's global-hotkey preference: unset (use the default chord),
    /// explicitly disabled (no hotkey), or a specific custom chord.
    ///
    /// This is NOT a secret — it is a key code and modifier bitmask, not a
    /// credential — so it belongs in UserDefaults like the rest of this
    /// file, never in the Keychain. Stored as JSON-encoded `Data` since
    /// `ShortcutPreference` is an enum with an associated value, which
    /// `UserDefaults` cannot store as a native property-list type directly.
    /// A missing or corrupt/unrecognized stored value decodes to `.unset`
    /// (see `ShortcutPreference.init(from:)`) rather than crashing.

    public var shortcutPreference: ShortcutPreference {
        get {
            guard let data = defaults.data(forKey: Keys.shortcutPreference) else { return .unset }
            return (try? JSONDecoder().decode(ShortcutPreference.self, from: data)) ?? .unset
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Keys.shortcutPreference)
        }
    }

    /// Whether the canned "gate opened" confirmation overlay/animation is
    /// shown after a successful open. Defaults to `true` — the overlay is
    /// the whole point of the feature.
    ///
    /// This is distinct from (and must not be confused with)
    /// `autoShowDoorVideoOnOpen` below, the separate preference for
    /// auto-playing the live door camera on open. This property governs
    /// only the canned confirmation animation.
    public var showOpenConfirmationOverlay: Bool {
        get {
            // UserDefaults.bool(forKey:) returns `false` for an absent key,
            // which would silently default this feature OFF — the opposite
            // of the intended default. So an absent key must be treated as
            // `true` explicitly; do not "simplify" this back to
            // `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.showOpenConfirmationOverlay) == nil
                ? true
                : defaults.bool(forKey: Keys.showOpenConfirmationOverlay)
        }
        set { defaults.set(newValue, forKey: Keys.showOpenConfirmationOverlay) }
    }

    /// Whether opening the gate also starts a LIVE door-camera video session
    /// in the confirmation overlay (bead gateopener-12h.6), alongside the
    /// canned confirmation animation `showOpenConfirmationOverlay` above
    /// governs. Defaults to `true` — this is the behavior the user asked
    /// for verbatim ("I get a 'session' of live video so I can see the gate
    /// opening"), so it must work out of the box with no configuration.
    ///
    /// DELIBERATELY A SEPARATE PREFERENCE from `showOpenConfirmationOverlay`,
    /// not a reuse of it: a live video session runs for the door's full
    /// ~28-30s natural session length (see `DoorVideoSession`/
    /// `DoorVideoFrameView`'s plateau detector), which is a much bigger
    /// on-screen commitment than the confirmation overlay's ~1.45s
    /// hold+fade. A user may reasonably want the instant "yes, it opened"
    /// confirmation on every single open (keep
    /// `showOpenConfirmationOverlay` on) without also getting a ~30-second
    /// video panel on screen every time (turn `autoShowDoorVideoOnOpen`
    /// off) — folding these into one toggle would remove that choice.
    /// Turning `showOpenConfirmationOverlay` off does NOT imply turning
    /// this off too: a user could in principle want live video without the
    /// canned animation, though in practice `OverlayWindowController`
    /// always shows the canned animation first (video arrives ~4-6s later
    /// and needs somewhere to land) — see that type's `handle(_:)`.
    public var autoShowDoorVideoOnOpen: Bool {
        get {
            // Same absent-key-means-true handling as
            // `showOpenConfirmationOverlay` above, and for the same reason:
            // `UserDefaults.bool(forKey:)`'s `false`-for-absent-key default
            // would silently ship this feature OFF for every user who has
            // never touched the toggle, which is the opposite of the
            // required default.
            defaults.object(forKey: Keys.autoShowDoorVideoOnOpen) == nil
                ? true
                : defaults.bool(forKey: Keys.autoShowDoorVideoOnOpen)
        }
        set { defaults.set(newValue, forKey: Keys.autoShowDoorVideoOnOpen) }
    }

    /// The most recent successful discovery result, already filtered to
    /// candidate gates (see `GateClient.candidateGates(from:)`), for the
    /// Settings gate picker (bead gateopener-672.10) to show without
    /// needing a fresh network round trip on every screen appearance.
    ///
    /// Stored as JSON-encoded `Data` since `[Endpoint]` is not a native
    /// property-list type `UserDefaults` can store directly (mirrors the
    /// `shortcutPreference` pattern above). A missing key, or data that
    /// fails to decode (corrupt/foreign format), reads back as `[]` rather
    /// than throwing or crashing — an empty picker with a "Refresh gates"
    /// call to action is always a safe fallback, whereas surfacing a
    /// decode error here would have no good UI to show it in.
    public var cachedGates: [Endpoint] {
        get {
            guard let data = defaults.data(forKey: Keys.cachedGates) else { return [] }
            return (try? JSONDecoder().decode([Endpoint].self, from: data)) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Keys.cachedGates)
        }
    }

    /// Whether the Control Center / Lock Screen / Home Screen widget "Open
    /// Gate" button (bead gateopener-672.16) is allowed to work while the
    /// device is locked. Defaults to `true` — the operator prioritises
    /// zero-friction one-tap opening, so out of the box the button works
    /// immediately after install with no configuration.
    ///
    /// This setting is the UI-facing half of a keychain accessibility
    /// choice: `AppEnvironment.make()` maps `true` to
    /// `KeychainAccessibility.afterFirstUnlockThisDeviceOnly` (readable
    /// while locked, as long as the device has been unlocked at least once
    /// since boot) and `false` to `.whenUnlockedThisDeviceOnly` (readable
    /// only while actively unlocked) when constructing the
    /// `KeychainCredentialStore`. See `CredentialStore.swift`'s
    /// `KeychainAccessibility` doc comment for what each class means in
    /// practice.
    public var allowOpenWhileLocked: Bool {
        get {
            // Same absent-key-means-true handling as
            // `showOpenConfirmationOverlay`/`autoShowDoorVideoOnOpen` above,
            // and for the same reason: `UserDefaults.bool(forKey:)`'s
            // `false`-for-absent-key default would silently ship this
            // feature OFF (requiring the device to be unlocked) for every
            // user who has never touched the toggle, which is the opposite
            // of the required default. Do not "simplify" this back to
            // `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.allowOpenWhileLocked) == nil
                ? true
                : defaults.bool(forKey: Keys.allowOpenWhileLocked)
        }
        set { defaults.set(newValue, forKey: Keys.allowOpenWhileLocked) }
    }

    /// Whether the live door-camera video should start automatically
    /// whenever the app is opened or returned to (bead gateopener-41m.12),
    /// independent of `autoShowDoorVideoOnOpen` above (which governs
    /// starting video alongside a gate OPEN, not app launch/foreground).
    /// Defaults to `true` — the user should see the door as soon as they
    /// open the app, with no configuration required.
    public var autoStartDoorVideoOnLaunch: Bool {
        get {
            // Same absent-key-means-true handling as
            // `showOpenConfirmationOverlay`/`autoShowDoorVideoOnOpen`/
            // `allowOpenWhileLocked` above, and for the same reason:
            // `UserDefaults.bool(forKey:)`'s `false`-for-absent-key default
            // would silently ship this feature OFF for every user who has
            // never touched the toggle, which is the opposite of the
            // required default. Do not "simplify" this back to
            // `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.autoStartDoorVideoOnLaunch) == nil
                ? true
                : defaults.bool(forKey: Keys.autoStartDoorVideoOnLaunch)
        }
        set { defaults.set(newValue, forKey: Keys.autoStartDoorVideoOnLaunch) }
    }

    /// Whether an "Open command accepted" notification is posted after the
    /// cloud accepted an open (iOS result notifications, bead gateopener-6qa.3). Failures are
    /// always announced regardless. Defaults to `true`.
    public var notifyOnOpenSuccess: Bool {
        get {
            // Absent key means true (same as `allowOpenWhileLocked`);
            // do not "simplify" to `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.notifyOnOpenSuccess) == nil
                ? true
                : defaults.bool(forKey: Keys.notifyOnOpenSuccess)
        }
        set { defaults.set(newValue, forKey: Keys.notifyOnOpenSuccess) }
    }

    /// The door-camera endpoint id discovered by a PAST video session (bead
    /// gateopener-41m.19), cached so a later video session in the same
    /// install can skip a live `gateClient.discover(aptId:)` round trip
    /// entirely. Deliberately SEPARATE from `cachedGates` above:
    /// `cachedGates` only ever holds the FILTERED candidate-gate list
    /// (`GateClient.candidateGates(from:)`, restricted to power-controller/
    /// `LOCK_GENERIC` endpoints — see `GateController.performFirstTimeSetup`/
    /// `refreshGates`), so the camera endpoint (a `VIP`-suffixed id) can
    /// never appear in it. `nil` means "no camera id cached yet" (first run,
    /// or invalidated — see below) — a live discovery is required in that
    /// case, distinguishing "we have never looked" from "we looked and there
    /// is definitively no camera" (the latter is a per-call
    /// `DoorVideoSessionError.cameraNotFound`, never cached).
    ///
    /// Setting `nil` removes the key. `DoorVideoSession` clears this back to
    /// `nil` if a cached id's `rtc/offer` PUT ever comes back HTTP 404/410
    /// (endpoint unknown), self-healing a stale cache without an operator
    /// having to sign out.
    public var cachedCameraEndpointId: String? {
        get { defaults.string(forKey: Keys.cachedCameraEndpointId) }
        set { defaults.set(newValue, forKey: Keys.cachedCameraEndpointId) }
    }

    /// Whether the app checks for updates on its own schedule (see
    /// `UpdateSchedulePolicy`). Defaults to `true`.
    public var automaticUpdateChecksEnabled: Bool {
        get {
            // Absent key means true (same as `allowOpenWhileLocked`);
            // do not "simplify" to `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.automaticUpdateChecksEnabled) == nil
                ? true
                : defaults.bool(forKey: Keys.automaticUpdateChecksEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.automaticUpdateChecksEnabled) }
    }

    /// The timestamp of the most recent update check, or `nil` if none.
    public var lastUpdateCheckDate: Date? {
        get { defaults.object(forKey: Keys.lastUpdateCheckDate) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastUpdateCheckDate) }
    }

    /// The most recent update version the user was notified about, so the
    /// same version is not announced twice.
    public var lastNotifiedUpdateVersion: String? {
        get { defaults.string(forKey: Keys.lastNotifiedUpdateVersion) }
        set { defaults.set(newValue, forKey: Keys.lastNotifiedUpdateVersion) }
    }

    /// Whether anonymous usage data may be shared. Defaults to `true`; the
    /// user can opt out. NOT cleared by `reset()`, so signing out never
    /// silently opts the user back in.
    public var telemetryEnabled: Bool {
        get {
            // Absent key means true (same as `allowOpenWhileLocked`);
            // do not "simplify" to `defaults.bool(forKey:)`.
            defaults.object(forKey: Keys.telemetryEnabled) == nil
                ? true
                : defaults.bool(forKey: Keys.telemetryEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.telemetryEnabled) }
    }

    /// True if and only if a non-empty `selectedEndpointId` is present.
    ///
    /// Deliberately NOT dependent on `aptId` — see the doc comment on
    /// `aptId` above for why.
    public var isConfigured: Bool {
        guard let id = selectedEndpointId else { return false }
        return !id.isEmpty
    }

    /// Clears every key listed in `Keys.all` (used by "Sign out"), which is
    /// every key this class owns except `telemetryEnabled`. Does not touch
    /// any other UserDefaults key.
    public func reset() {
        for key in Keys.all {
            defaults.removeObject(forKey: key)
        }
    }
}
