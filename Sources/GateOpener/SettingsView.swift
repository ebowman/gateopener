import AppKit
import SwiftUI
import GateOpenerCore

/// The SwiftUI content of the Settings window (bead gateopener-4ub.9).
///
/// Hosted by `SettingsWindowController` via `NSHostingController`. Binds
/// directly to the shared `GateControllerObservable`, and routes every
/// mutation through `GateControllerObservable.controller` (never writes
/// `AppSettings` directly) so `onStateChange`-driven observers (the status
/// item, this view) stay consistent — see the routing-rule doc comment on
/// `GateController`.
///
/// NOTE on the `aptId` field mentioned in the original bead description:
/// CANCELLED per the bead's notes (live-verified 2026-08-27 as unnecessary
/// for discovery). No aptId control appears anywhere in this view.
struct SettingsView: View {
    @Bindable var observable: GateControllerObservable

    /// Which of the two top-level forms to show, derived from
    /// `observable.state`: `.needsSetup` is the ONLY state that means "no
    /// usable credentials or no selected gate yet" (see `GateState`'s doc
    /// comment in `GateOpenerCore`), so this can never drift from the real
    /// signed-in state the way a separately-tracked `@State` bool could.
    private var isSignedIn: Bool {
        observable.state != .needsSetup
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("GateOpener Settings")
                .font(.title2)
                .bold()

            LaunchAtLoginSectionView(observable: observable)

            AutomaticUpdateChecksSectionView(observable: observable)

            if let telemetryConsent = observable.telemetryConsent {
                TelemetryConsentSectionView(consent: telemetryConsent)
            }

            Divider()

            GlobalHotkeySectionView(observable: observable)

            Divider()

            ShowOpenOverlaySectionView()

            AutoShowDoorVideoOnOpenSectionView()

            Divider()

            if isSignedIn {
                SignedInView(observable: observable)
            } else {
                SignInFormView(observable: observable)
            }

            Divider()

            LogSectionView(observable: observable)
        }
        .padding(20)
        .frame(minWidth: 420, idealWidth: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Launch at Login

/// "Launch at Login" toggle (bead gateopener-4ub.11), backed by
/// `SMAppService.mainApp` via the `LaunchAtLogin` helper.
///
/// Deliberately does NOT keep a persisted/cached boolean of its own: the
/// toggle's `@State` is only ever a mirror of `LaunchAtLogin.isEnabled`
/// (the true `SMAppService.mainApp.status`), refreshed on `.task` (view
/// appears) and again after every write attempt — so it can never show
/// "on" while the system actually has it registered "off" or vice versa.
private struct LaunchAtLoginSectionView: View {
    let observable: GateControllerObservable

    @State private var isEnabled = false
    @State private var isUpdating = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Launch at Login", isOn: launchAtLoginBinding)
                .disabled(isUpdating)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .task {
            refreshFromSystem()
        }
    }

    /// A binding that optimistically reflects the requested value in the
    /// UI, then immediately reconciles `isEnabled` back to the TRUE
    /// post-write status — including on failure, where it reverts to
    /// whatever `SMAppService.mainApp.status` actually reports rather than
    /// trusting the toggle gesture. The toggle never "lies".
    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { newValue in
                setEnabled(newValue)
            }
        )
    }

    private func refreshFromSystem() {
        isEnabled = LaunchAtLogin.isEnabled
    }

    private func setEnabled(_ newValue: Bool) {
        errorMessage = nil
        isUpdating = true
        let wasEnabled = LaunchAtLogin.isEnabled
        do {
            try LaunchAtLogin.setEnabled(newValue)
        } catch {
            // `LaunchAtLogin.setEnabled` is a typed `throws(LaunchAtLoginError)`,
            // so `error` here is always a `LaunchAtLoginError` carrying a
            // short, human-readable message — never a raw `Error`.
            errorMessage = error.message
        }
        // Reconcile to the REAL status regardless of success or failure —
        // this is what makes the toggle never lie about its state.
        refreshFromSystem()
        observable.telemetryRecorder?.recordSettingChange(.launchAtLogin, from: wasEnabled, to: isEnabled)
        isUpdating = false
    }
}

// MARK: - Automatic update checks

/// "Automatically check for updates" toggle and "Last checked" line, backed by
/// `AppSettings` in the same way as `ShowOpenOverlaySectionView` below (same
/// mock-mode caveat). `observable.updateScheduler` is nil in mock mode and in
/// an unbundled binary, so the toggle starts no scheduler there.
private struct AutomaticUpdateChecksSectionView: View {
    let observable: GateControllerObservable

    @State private var lastCheck: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Automatically check for updates", isOn: automaticChecksBinding)

            Text(UpdateAnnouncement.lastCheckedText(lastCheck))
                .foregroundStyle(.secondary)
                .font(.callout)
        }
        .task {
            refresh()
        }
        // The Settings window is reused, and `.task` does not run again when
        // it is reopened.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refresh()
        }
    }

    private var automaticChecksBinding: Binding<Bool> {
        Binding(
            get: { AppSettings().automaticUpdateChecksEnabled },
            set: { enabled in
                observable.telemetryRecorder?.recordSettingChange(
                    .automaticUpdateChecks,
                    from: AppSettings().automaticUpdateChecksEnabled,
                    to: enabled
                )
                AppSettings().automaticUpdateChecksEnabled = enabled
                if enabled {
                    observable.updateScheduler?.start()
                } else {
                    observable.updateScheduler?.stop()
                }
            }
        )
    }

    private func refresh() {
        lastCheck = AppSettings().lastUpdateCheckDate
    }
}

// MARK: - Anonymous usage data

private struct TelemetryConsentSectionView: View {
    let consent: TelemetryConsentController

    @State private var isEnabled: Bool

    init(consent: TelemetryConsentController) {
        self.consent = consent
        _isEnabled = State(initialValue: consent.isEnabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(TelemetryConsentController.toggleTitle, isOn: binding)

            Text(TelemetryConsentController.footer)
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Link(
                TelemetryConsentController.documentationLinkTitle,
                destination: TelemetryConsentController.documentationURL
            )
            .font(.callout)
        }
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { enabled in
                consent.setEnabled(enabled)
                isEnabled = consent.isEnabled
            }
        )
    }
}

// MARK: - Show open confirmation overlay

/// "Show overlay when opening the gate" toggle (bead gateopener-9kk.7),
/// backed directly by `AppSettings.showOpenConfirmationOverlay`.
///
/// Much simpler than `LaunchAtLoginSectionView` above: there is no external
/// system authority to reconcile against (unlike `SMAppService.mainApp`),
/// no async write, and no failure mode — `UserDefaults` writes are
/// synchronous and effectively cannot fail — so a plain `Binding` computed
/// directly over `AppSettings` is the right, minimal idiom here. Reads and
/// writes go straight through `AppSettings(defaults: .standard)`,
/// constructed fresh on each access — the SAME pattern already used for
/// display-only reads elsewhere in this file (see `AccountSectionView
/// .displaySelectedGateName` and `GatePickerView`'s picker binding above).
///
/// This is safe for a real launch (`AppSettings()`'s `.standard` suite is
/// exactly what `AppDelegate` also constructs and hands to
/// `OverlayWindowController`), but — like those other call sites — carries
/// the same known mock-mode caveat: under `GATEOPENER_MOCK=1`,
/// `AppDelegate` builds its shared `appSettings`/`OverlayWindowController`
/// over a THROWAWAY `UserDefaults` suite (see the doc comment above the
/// `OverlayWindowController(appSettings:)` call site in
/// `GateOpenerApp.swift`), which this view has no access to — there is no
/// public accessor for that shared instance on `GateController`/
/// `GateControllerObservable` (unlike `shortcutPreference`, which got a
/// dedicated routed read/write path). So under mock mode this toggle reads
/// and writes `.standard`, not the mock suite the running app actually
/// consults, and would appear to have no effect. Harmless for the
/// self-test (which never opens Settings) but flagged here for the human
/// checklist, exactly as the existing comments in this file already do for
/// `displaySelectedGateName`/`GatePickerView`.
private struct ShowOpenOverlaySectionView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Show overlay when opening the gate", isOn: showOverlayBinding)
        }
    }

    private var showOverlayBinding: Binding<Bool> {
        Binding(
            get: { AppSettings().showOpenConfirmationOverlay },
            set: { AppSettings().showOpenConfirmationOverlay = $0 }
        )
    }
}

// MARK: - Auto-show live door video on open

/// "Show live door video when opening the gate" toggle (bead
/// gateopener-12h.6), backed directly by `AppSettings
/// .autoShowDoorVideoOnOpen` — see that property's doc comment for why this
/// is a SEPARATE preference from `showOpenConfirmationOverlay` above, rather
/// than folded into it: a live video session runs for the door's full
/// ~28-30s natural length, a much bigger on-screen commitment than the
/// canned confirmation's ~1.45s hold+fade, so a user may reasonably want
/// one without the other.
///
/// Structurally identical to `ShowOpenOverlaySectionView` above (same
/// caveats apply verbatim, including the `GATEOPENER_MOCK=1` throwaway-suite
/// note — see that type's doc comment for the full explanation, not
/// repeated here).
private struct AutoShowDoorVideoOnOpenSectionView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Show live door video when opening the gate", isOn: autoShowDoorVideoBinding)
        }
    }

    private var autoShowDoorVideoBinding: Binding<Bool> {
        Binding(
            get: { AppSettings().autoShowDoorVideoOnOpen },
            set: { AppSettings().autoShowDoorVideoOnOpen = $0 }
        )
    }
}

// MARK: - Global hotkey

/// Editable display of the global hotkey (bead gateopener-3vq.3/.4): a
/// click-to-activate `ShortcutRecorderView` lets the operator record a new
/// chord, explicitly clear it to "no shortcut", or reset to the default,
/// replacing the previous read-only display from bead gateopener-iif.2.
///
/// PERSISTENCE + ROUTING (bead gateopener-3vq.4): every write funnels
/// through `observable.setShortcutPreference(_:)` — the ONE path that both
/// persists to `AppSettings` (via `GateController.setShortcutPreference(_:)`)
/// AND applies the same value live to `GlobalHotkey`. This view (and
/// `ShortcutRecorderView`'s binding below) never writes `AppSettings` or
/// calls `globalHotkey.apply(_:)` directly — a direct write from a SwiftUI
/// view fires no change notification and would silently desync bound UI,
/// exactly the trap documented in `gateopener-4ub.7`'s notes.
///
/// "Reset to Default" persists `.unset`, NOT `.custom(defaultChord)`, so
/// "following the default" stays distinguishable from "happened to pick the
/// default chord" — a future change to `KeyboardShortcut.defaultChord` must
/// carry through for an operator who never explicitly chose a chord.
///
/// `preference` is local `@State` used only as the two-way binding
/// `ShortcutRecorderView` needs for its internal recording state machine
/// (idle/recording, Escape-revert, etc. — see that file). It is seeded from
/// `observable`'s persisted+live state on `.task` and re-seeded whenever
/// `observable` republishes (the `.onChange` below), so it can never drift
/// from the actual persisted/registered truth for long; the state machine
/// itself always finishes by routing back through
/// `observable.setShortcutPreference(_:)`.
private struct GlobalHotkeySectionView: View {
    let observable: GateControllerObservable

    @State private var preference: ShortcutPreference = .unset
    @State private var validationMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Keyboard Shortcut").font(.headline)

            HStack(spacing: 8) {
                Text("Open Gate:")

                ShortcutRecorderView(preference: recorderPreferenceBinding, validationMessage: $validationMessage)
                    .frame(width: 160, height: 24)

                // Explicit "no shortcut" affordance (the operator's
                // literal request): a visible ✕ button, not a hidden
                // gesture. Always present (not just when a chord is set)
                // so it is discoverable, but a no-op if already disabled.
                Button {
                    setPreference(.disabled)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("No shortcut")
                .disabled(isDisabled)

                Button("Reset to Default") {
                    // .unset, NOT .custom(defaultChord) — see the type doc
                    // comment above for why the distinction matters.
                    setPreference(shortcutResetPreference)
                }
                .controlSize(.small)
            }

            if let validationMessage {
                Text(validationMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if let error = observable.globalHotkey?.lastRegistrationError {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if isDisabled {
                Text("No shortcut.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else if observable.globalHotkey?.isRegistered != true {
                Text("Shortcut not yet registered.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
        .task {
            seedFromLiveHotkey()
        }
    }

    private var isDisabled: Bool {
        if case .disabled = preference { return true }
        return false
    }

    /// The binding handed to `ShortcutRecorderView`. Reads mirror local
    /// `@State` (so the recorder's internal state machine — idle/recording,
    /// Escape-revert-to-prior-value — has an ordinary `Binding` to work
    /// with), but every WRITE is intercepted here and routed through
    /// `setPreference(_:)` rather than assigning `preference` directly, so
    /// EVERY recorder outcome (a captured chord, ✕/Delete-to-clear,
    /// Escape-cancel-revert) reaches `observable.setShortcutPreference(_:)`
    /// — the single persist-and-apply path — the same way the ✕ and "Reset
    /// to Default" buttons already do. This is what closes the gap: the
    /// recorder previously wrote local `@State` directly and relied on a
    /// separate `.onChange` to apply (but never persist) it.
    private var recorderPreferenceBinding: Binding<ShortcutPreference> {
        Binding(
            get: { preference },
            set: { setPreference($0) }
        )
    }

    /// Seeds local `@State` from the CURRENT observable/GlobalHotkey truth
    /// so this view never starts out (or silently drifts to) showing a
    /// stale value that disagrees with what is actually registered.
    /// Reconciliation, not the raw requested preference, is what gets
    /// displayed: if `GlobalHotkey.isDisabled` is true (the persisted
    /// `.disabled` case, including immediately after a fresh launch that
    /// applied a persisted `.disabled` preference), this shows `.disabled`;
    /// otherwise it always mirrors `currentChord`/`isRegistered` — the
    /// ACTUALLY-registered chord — never a stale requested-but-failed one.
    private func seedFromLiveHotkey() {
        guard let globalHotkey = observable.globalHotkey else { return }
        if globalHotkey.isDisabled {
            preference = .disabled
        } else if let chord = globalHotkey.currentChord {
            preference = .custom(chord)
        } else {
            // Nothing is registered and it is not a deliberate .disabled —
            // i.e. a registration failure with no working fallback. Fall
            // back to displaying .unset (no specific chord to show); the
            // `lastRegistrationError` message above is what actually
            // communicates the failure to the operator.
            preference = .unset
        }
    }

    /// THE single call site through which this view changes the shortcut
    /// preference: updates local `@State` (so the recorder/✕/Reset buttons
    /// see themselves reflected immediately) AND persists+applies via
    /// `observable.setShortcutPreference(_:)` — the one path that writes
    /// `AppSettings` and calls `GlobalHotkey.apply(_:)` together. After
    /// applying, re-seeds from the live `GlobalHotkey` so the displayed
    /// state reconciles to what is ACTUALLY registered — e.g. if the
    /// requested chord failed to register (already owned by another app),
    /// this view ends up showing whatever chord is genuinely still working
    /// (the restored previous chord), never the failed request, while
    /// `lastRegistrationError` surfaces the failure alongside it.
    private func setPreference(_ newValue: ShortcutPreference) {
        validationMessage = nil
        observable.setShortcutPreference(newValue)
        seedFromLiveHotkey()
    }
}

// MARK: - Sign-in form (not configured / signed out)

private struct SignInFormView: View {
    let observable: GateControllerObservable

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        !isSigningIn && !username.isEmpty && !password.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in with your Comelit account")
                .font(.headline)

            TextField("Email", text: $username)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
                #if os(macOS)
                .textContentType(.username)
                #endif

            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                #if os(macOS)
                .textContentType(.password)
                #endif

            HStack {
                Button("Sign In") {
                    signIn()
                }
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)

                if isSigningIn {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    private func signIn() {
        // Local copies so the password never lingers in `@State` any
        // longer than needed for the call below; both are cleared from
        // `@State` immediately after the attempt completes (success or
        // failure) rather than kept around for redisplay.
        let user = username
        let pass = password

        errorMessage = nil
        isSigningIn = true

        Task { @MainActor in
            defer {
                isSigningIn = false
                // Never keep the password around longer than the call.
                password = ""
            }
            do {
                try await observable.controller.performFirstTimeSetup(username: user, password: pass)
                // On success the view switches to `SignedInView` because
                // `isSignedIn` (derived from `observable.state`, which
                // `performFirstTimeSetup` updates to `.idle`) flips —
                // nothing further to do here.
                username = ""
            } catch {
                // `.invalidCredentials` must read EXACTLY "Wrong username
                // or password" per the bead's done-criteria; that mapping
                // lives in `GateErrorMessage.short(for:)`.
                errorMessage = GateErrorMessage.short(for: error)
            }
        }
    }
}

// MARK: - Signed-in view

private struct SignedInView: View {
    let observable: GateControllerObservable

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AccountSectionView(observable: observable)
            Divider()
            GatePickerView(observable: observable)
            Divider()
            TestSectionView(observable: observable)
        }
    }
}

// MARK: - Account section (username, change password, sign out)

private struct AccountSectionView: View {
    let observable: GateControllerObservable

    @State private var isChangingPassword = false
    @State private var newPassword = ""
    @State private var changePasswordUsername = ""
    @State private var isSubmittingChange = false
    @State private var changeError: String?
    @State private var changeSucceeded = false

    @State private var isConfirmingSignOut = false

    /// Read-only display lookups.
    ///
    /// `GateController` (`Sources/GateOpenerCore/GateController.swift`,
    /// off-limits to this bead) does not expose its private
    /// `appSettings`/`credentialStore` for reading, so this view reads them
    /// directly for DISPLAY ONLY — never mutates through them (every
    /// mutation still goes through `observable.controller`'s own methods).
    /// This is safe in both modes: the real `KeychainCredentialStore`'s
    /// service name is a fixed constant (not environment-dependent), and in
    /// `GATEOPENER_MOCK=1` mode the controller itself uses an in-memory
    /// `MockCredentialStore`, so this read never touches (or is touched by)
    /// mock state — it simply returns nil/whatever the real keychain holds.
    /// `AppSettings()` (`.standard`) HAS a known mock-mode caveat: under
    /// `GATEOPENER_MOCK=1` the controller uses a throwaway UserDefaults
    /// suite for its own reads/writes (see the doc comment in
    /// `GateOpenerApp.swift`), so this display-only read of `.standard`
    /// will not reflect the mock gate name while running the self-test —
    /// harmless for the self-test (which never opens Settings) but flagged
    /// here for the human checklist (bead .12).
    private var displayUsername: String? {
        try? KeychainCredentialStore().loadCredentials()?.username
    }

    private var displaySelectedGateName: String? {
        AppSettings().selectedEndpointName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Account").font(.headline)

            if let username = displayUsername {
                Text(username)
                    .font(.body)
            }

            if let gateName = displaySelectedGateName {
                Text("Selected gate: \(gateName)")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Change password…") {
                    changePasswordUsername = displayUsername ?? ""
                    newPassword = ""
                    changeError = nil
                    changeSucceeded = false
                    isChangingPassword = true
                }

                Button("Sign Out") {
                    isConfirmingSignOut = true
                }
                .foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $isChangingPassword) {
            ChangePasswordSheet(
                observable: observable,
                username: $changePasswordUsername,
                newPassword: $newPassword,
                isSubmitting: $isSubmittingChange,
                errorMessage: $changeError,
                succeeded: $changeSucceeded,
                isPresented: $isChangingPassword
            )
        }
        .confirmationDialog(
            "Sign out of GateOpener?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                observable.controller.signOut()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your stored credentials from the Keychain. You will need to sign in again to open the gate.")
        }
    }
}

/// Modal sheet for "Change password…". Re-saves credentials to the
/// keychain and re-logs in, routed entirely through
/// `controller.performFirstTimeSetup` (the only method that both saves
/// credentials and re-authenticates) rather than a direct
/// `CredentialStore` write.
private struct ChangePasswordSheet: View {
    let observable: GateControllerObservable
    @Binding var username: String
    @Binding var newPassword: String
    @Binding var isSubmitting: Bool
    @Binding var errorMessage: String?
    @Binding var succeeded: Bool
    @Binding var isPresented: Bool

    private var canSubmit: Bool {
        !isSubmitting && !username.isEmpty && !newPassword.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Change Password").font(.headline)

            TextField("Email", text: $username)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)

            SecureField("New password", text: $newPassword)
                .textFieldStyle(.roundedBorder)

            if isSubmitting {
                ProgressView().controlSize(.small)
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            if succeeded {
                Text("Password updated.")
                    .foregroundStyle(.green)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    isPresented = false
                }
                Button("Save") {
                    submit()
                }
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 360)
    }

    private func submit() {
        let user = username
        let pass = newPassword
        errorMessage = nil
        isSubmitting = true

        Task { @MainActor in
            defer {
                isSubmitting = false
                // Never linger in `@State` beyond the call.
                newPassword = ""
            }
            do {
                try await observable.controller.performFirstTimeSetup(username: user, password: pass)
                succeeded = true
            } catch {
                errorMessage = GateErrorMessage.short(for: error)
            }
        }
    }
}

// MARK: - Gate picker

private struct GatePickerView: View {
    let observable: GateControllerObservable

    @State private var candidates: [Endpoint] = []
    @State private var isRefreshing = false
    @State private var refreshError: String?
    @State private var selectedEndpointId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Gate").font(.headline)

            HStack {
                if candidates.isEmpty {
                    Text("No candidates yet — tap Refresh.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Gate", selection: Binding(
                        get: { selectedEndpointId ?? AppSettings().selectedEndpointId },
                        set: { newId in
                            selectedEndpointId = newId
                            if let endpoint = candidates.first(where: { $0.endpointId == newId }) {
                                observable.controller.selectGate(endpoint)
                            }
                        }
                    )) {
                        ForEach(candidates) { endpoint in
                            Text(pickerLabel(for: endpoint))
                                .tag(Optional(endpoint.endpointId))
                        }
                    }
                    .labelsHidden()
                }

                Button {
                    refresh()
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Refresh")
                    }
                }
                .disabled(isRefreshing)
            }

            if let refreshError {
                Text(refreshError)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .task {
            // Best-effort initial population so the picker is not empty on
            // first open; a failure here is inline-only and never clears
            // any existing selection (there is none to clear yet at this
            // point beyond what AppSettings already has).
            refresh()
        }
    }

    private func pickerLabel(for endpoint: Endpoint) -> String {
        let category = endpoint.displayCategories.first ?? "device"
        return "\(endpoint.friendlyName) — \(category)"
    }

    private func refresh() {
        isRefreshing = true
        refreshError = nil

        Task { @MainActor in
            defer { isRefreshing = false }
            do {
                let result = try await observable.controller.refreshGates()
                candidates = result
            } catch {
                // Discovery failure: show inline, and — critically — do NOT
                // clear `candidates` (leaves any already-working selection
                // visible/usable) or touch AppSettings.
                refreshError = GateErrorMessage.short(for: error)
            }
        }
    }
}

// MARK: - Test button

private struct TestSectionView: View {
    let observable: GateControllerObservable

    @State private var isTesting = false
    @State private var resultMessage: String?
    @State private var resultIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Test").font(.headline)

            Button {
                runTest()
            } label: {
                if isTesting {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Test — this will actually open the gate")
                }
            }
            .disabled(isTesting)

            if let resultMessage {
                Text(resultMessage)
                    .foregroundStyle(resultIsError ? .red : .green)
                    .font(.callout)
            }
        }
    }

    private func runTest() {
        isTesting = true
        resultMessage = nil
        resultIsError = false

        Task { @MainActor in
            // No source of its own for the Settings test button.
            await observable.controller.openGate(source: .macMenu)
            isTesting = false
            switch observable.state {
            case .succeeded:
                resultMessage = "Open command accepted."
                resultIsError = false
            case .failed(let message):
                resultMessage = message
                resultIsError = true
            default:
                // .opening/.idle/.needsSetup: openGate() already awaited
                // completion, so this is only reachable if the auto-reset
                // already fired back to .idle before this line ran.
                resultMessage = nil
            }
        }
    }
}

// MARK: - Log section

/// "Show Log" disclosure with a Copy button (bead gateopener-4ub.10).
///
/// Reads `observable.eventLog` (set once by `AppDelegate` — see
/// `GateOpenerApp.swift`) and renders its current contents via
/// `EventLog.formattedText()`. Read-only: this view never calls any
/// mutating method on `EventLog` (no `clear()`, no direct `append`; there
/// is no public `append` to call anyway).
private struct LogSectionView: View {
    let observable: GateControllerObservable

    @State private var isExpanded = false
    @State private var didCopy = false

    private var logText: String {
        observable.eventLog?.formattedText() ?? ""
    }

    var body: some View {
        DisclosureGroup("Show Log", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if logText.isEmpty {
                    Text("No events logged yet.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                } else {
                    ScrollView {
                        Text(logText)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }

                HStack {
                    Button("Copy") {
                        copyLogToPasteboard()
                    }
                    .disabled(logText.isEmpty)

                    if didCopy {
                        Text("Copied.")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    private func copyLogToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(logText, forType: .string)
        didCopy = true
    }
}
