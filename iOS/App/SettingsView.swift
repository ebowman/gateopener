import SwiftUI
import GateOpenerCore
import Security
import UIKit
import UserNotifications

/// The Settings screen presented from `MainView`'s gear button (bead
/// gateopener-672.10).
///
/// Every mutation the user can trigger here is routed through
/// `observable.controller` (never a direct write to `AppSettings`), so
/// `onStateChange`-driven observers (the widget snapshot, this screen
/// itself) never drift out of sync — see the routing-rule doc comment on
/// `GateController`.
///
/// Filtering of which endpoints count as candidate gates lives ENTIRELY in
/// `GateClient.candidateGates(from:)` (already applied by both
/// `GateController.refreshGates()` and `performFirstTimeSetup()` before the
/// result is ever persisted to `appSettings.cachedGates`). This view must
/// not re-filter `appSettings.cachedGates` — it is trusted to already be
/// the filtered list.
struct SettingsView: View {
    var environment: AppEnvironment
    var observable: GateControllerObservable
    var appSettings: AppSettings

    @Environment(\.dismiss) private var dismiss
    @Environment(\.watchSync) private var watchSync

    /// Bumped after every mutation made through this view (gate selection,
    /// toggle flips) so SwiftUI re-renders reads of `appSettings`, which is
    /// a plain (non-`@Observable`) class — see `AppSettings`'s file-level
    /// doc comment on why `GateOpenerCore` cannot depend on the Observation
    /// framework. This mirrors the pattern already used by
    /// `GateControllerObservable` (an app-layer wrapper) but inline, since
    /// this view needs no other wrapping behavior.
    @State private var refreshToken = 0

    @State private var isRefreshing = false
    @State private var refreshErrorMessage: String?
    @State private var isConfirmingSignOut = false
    @State private var lockScreenErrorMessage: String?
    @State private var isConfirmingClearVideoLogs = false
    @State private var notificationsDenied = false
    @State private var shareRequest: ShareRequest?
    @State private var isShareFailed = false

    /// The full text of the last persisted `VideoDiagnostics` log (bead
    /// gateopener-672.27), or `nil` if none has ever been persisted. Loaded
    /// via `reloadVideoDiagnostics()` on appear and whenever `refreshToken`
    /// changes, since a video session run from elsewhere in the app (the
    /// door-video overlay) persists to the shared app-group defaults
    /// out-of-process from this view's perspective within the same process
    /// but not observed by any `@State`/`@Observable` wiring this view
    /// already has.
    @State private var videoDiagnosticsText: String?

    /// The full rolling video-diagnostics HISTORY (bead gateopener-41m.20):
    /// every recent session's diagnostics block plus interleaved pin/
    /// coordinator events, or `nil` if the history is empty. Reloaded
    /// alongside `videoDiagnosticsText` — see `reloadVideoDiagnostics()`.
    @State private var videoDiagnosticsHistoryText: String?

    private var username: String? {
        (try? environment.credentialStore.loadCredentials())?.username
    }

    private var appVersion: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        return "\(shortVersion) (\(build))"
    }

    private static let repositoryURL = URL(string: "https://github.com/ebowman/gateopener")!

    /// The one-line unofficial-client disclaimer, mirrored from
    /// `DISCLAIMER.md`'s opening sentence (kept as a literal string here
    /// rather than loaded from the file at runtime, since `DISCLAIMER.md`
    /// is not bundled into the app).
    private static let disclaimerLine =
        "GateOpener is an unofficial, third-party client and is not affiliated with, endorsed by, sponsored by, or in any way officially connected to Comelit Group S.p.A."

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private var lastUpdatedText: String {
        guard let date = appSettings.lastDiscoveryDate else { return "Never" }
        return "Last updated \(Self.relativeDateFormatter.localizedString(for: date, relativeTo: Date()))"
    }

    var body: some View {
        NavigationStack {
            Form {
                defaultGateSection
                videoSection
                quickAccessSection
                lockScreenSection
                if let watchSync { WatchSyncSection(sync: watchSync) }
                notificationsSection
                accountSection
                videoDiagnosticsSection
                diagnosticsSection
                aboutSection
            }
            // Reading `refreshToken` here (even though its value is never
            // used for anything) registers it as a body dependency, so
            // bumping it after a mutation to the plain (non-`@Observable`)
            // `appSettings` class — see this file's field-level doc
            // comment on `refreshToken` — reliably triggers a re-render of
            // every section above that reads `appSettings` directly.
            .id(refreshToken)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                reloadVideoDiagnostics()
                ShareRequest.removeStaleFiles(prefix: ShareLogFile.videoLogPrefix)
            }
            .task { await reloadNotificationAuthorization() }
            .onChange(of: refreshToken) { _, _ in reloadVideoDiagnostics() }
            // Outside `.id(refreshToken)`, so a Form rebuild cannot drop it.
            .logShareSheet(request: $shareRequest, failed: $isShareFailed)
        }
    }

    // MARK: - Default gate

    private var defaultGateSection: some View {
        Section {
            if appSettings.cachedGates.isEmpty {
                refreshGatesRow
            } else {
                Picker("Default gate", selection: selectedEndpointIdBinding) {
                    ForEach(appSettings.cachedGates) { gate in
                        Text(gate.friendlyName).tag(Optional(gate.endpointId))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            if !appSettings.cachedGates.isEmpty {
                refreshGatesRow
            }

            if let refreshErrorMessage {
                Text(refreshErrorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Default gate")
        } footer: {
            Text(lastUpdatedText)
        }
    }

    /// A `Binding` over `appSettings.selectedEndpointId` that routes writes
    /// through `controller.selectGate(_:)` (never a direct `AppSettings`
    /// write — see this file's routing-rule doc comment) and re-publishes
    /// the widget snapshot so the widget picks up the new gate name
    /// immediately, not just on the next state transition.
    private var selectedEndpointIdBinding: Binding<String?> {
        Binding(
            get: { appSettings.selectedEndpointId },
            set: { newId in
                guard let newId, let gate = appSettings.cachedGates.first(where: { $0.endpointId == newId }) else { return }
                observable.controller.selectGate(gate)
                // Trigger (c): default gate changed.
                watchSync?.pushNow(reason: "select-gate")
                environment.publishSnapshot()
                refreshToken += 1
            }
        )
    }

    private var refreshGatesRow: some View {
        Button {
            Task { await refreshGates() }
        } label: {
            HStack {
                Text("Refresh gates")
                Spacer()
                if isRefreshing {
                    ProgressView()
                }
            }
        }
        .disabled(isRefreshing)
    }

    private func refreshGates() async {
        isRefreshing = true
        refreshErrorMessage = nil
        defer { isRefreshing = false }

        do {
            _ = try await observable.controller.refreshGates()
            refreshToken += 1
        } catch {
            refreshErrorMessage = "Could not refresh gates"
        }
    }

    // MARK: - Video

    private var videoSection: some View {
        Section {
            Toggle("Show door camera when opening", isOn: autoShowDoorVideoOnOpenBinding)
            Toggle("Show door camera when app opens", isOn: autoStartDoorVideoOnLaunchBinding)
        } header: {
            Text("Video")
        } footer: {
            Text("Starts the live camera whenever you open GateOpener.")
        }
    }

    private var autoShowDoorVideoOnOpenBinding: Binding<Bool> {
        Binding(
            get: { appSettings.autoShowDoorVideoOnOpen },
            set: { newValue in
                appSettings.autoShowDoorVideoOnOpen = newValue
                refreshToken += 1
            }
        )
    }

    private var autoStartDoorVideoOnLaunchBinding: Binding<Bool> {
        Binding(
            get: { appSettings.autoStartDoorVideoOnLaunch },
            set: { newValue in
                appSettings.autoStartDoorVideoOnLaunch = newValue
                refreshToken += 1
            }
        )
    }

    // MARK: - Quick access

    /// Text-only hint row (bead gateopener-672.15 step 3) pointing the
    /// operator at the three one-tap surfaces `OpenGateIntent` powers:
    /// the Control Center control (`GateControl`), the Action Button, and
    /// the Home/Lock Screen widget (`GateWidget`). Deliberately its own
    /// section — named "Quick access" rather than folded into "Lock
    /// Screen" — so gateopener-672.16's "Allow opening while locked"
    /// toggle can still land in `lockScreenSection` without reshuffling
    /// this content.
    private var quickAccessSection: some View {
        Section {
            Text("Control Center: tap + in Control Center, then Add a Control → GateOpener → Open Gate.")
            Text("Action Button: Settings → Action Button → Controls → Open Gate.")
            Text("Home Screen: touch and hold the Home Screen, tap +, then add the GateOpener widget.")
        } header: {
            Text("Quick access")
        } footer: {
            Text("Open the gate from Control Center, the Action Button, or a Home Screen widget without opening this app.")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    // MARK: - Lock Screen

    private var lockScreenSection: some View {
        Section {
            Toggle("Allow opening while locked", isOn: allowOpenWhileLockedBinding)

            if let lockScreenErrorMessage {
                Text(lockScreenErrorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Lock Screen")
        } footer: {
            Text("When off, the Control Center and Lock Screen buttons only work after you unlock your iPhone.")
        }
    }

    /// A `Binding` over `appSettings.allowOpenWhileLocked` that, on change,
    /// persists the new value and immediately applies it to the Keychain
    /// via `environment.updateKeychainAccessibility(allowWhileLocked:)`
    /// (which rewrites any already-stored credentials/tokens in place and
    /// swaps in a freshly-accessibility-configured `credentialStore` for
    /// future saves — see that method's doc comment for exactly what it
    /// does and does not rebuild). On failure, the setting AND the
    /// displayed toggle are both reverted to the previous value, and the
    /// short failure message is shown inline via `lockScreenErrorMessage`.
    private var allowOpenWhileLockedBinding: Binding<Bool> {
        Binding(
            get: { appSettings.allowOpenWhileLocked },
            set: { newValue in
                let previousValue = appSettings.allowOpenWhileLocked
                lockScreenErrorMessage = nil
                appSettings.allowOpenWhileLocked = newValue
                Task {
                    do {
                        try await environment.updateKeychainAccessibility(allowWhileLocked: newValue)
                    } catch {
                        appSettings.allowOpenWhileLocked = previousValue
                        lockScreenErrorMessage = shortErrorMessage(for: error)
                    }
                    refreshToken += 1
                }
            }
        )
    }

    // MARK: - Notifications

    private var notificationsSection: some View {
        Section {
            Toggle("Notify when the gate opens", isOn: notifyOnOpenSuccessBinding)
        } header: {
            Text("Notifications")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("A notification with a distinct sound tells you the result, even when your iPhone is locked. Failures are always announced.")
                if notificationsDenied {
                    Text("Notifications are turned off for GateOpener. Enable them in iOS Settings > Notifications.")
                }
            }
        }
    }

    private var notifyOnOpenSuccessBinding: Binding<Bool> {
        Binding(
            get: { appSettings.notifyOnOpenSuccess },
            set: { newValue in
                appSettings.notifyOnOpenSuccess = newValue
                refreshToken += 1
            }
        )
    }

    private func reloadNotificationAuthorization() async {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsDenied = (status == .denied)
    }

    // MARK: - Account

    private var accountSection: some View {
        Section {
            if let username {
                Text("Signed in as \(username)")
                    .foregroundStyle(.secondary)
            }

            Button("Sign Out", role: .destructive) {
                isConfirmingSignOut = true
            }
        } header: {
            Text("Account")
        }
        .confirmationDialog(
            "Sign out of GateOpener?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                observable.controller.signOut()
                // Trigger (e): after signOut() completed -> pushes .signedOut.
                watchSync?.pushNow(reason: "sign-out")
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your stored credentials from the Keychain. You will need to sign in again to open the gate.")
        }
    }

    // MARK: - Video diagnostics

    /// Bead gateopener-672.27: the operator-facing surface for the release-
    /// build diagnostics `DoorVideoSession`/`VideoDiagnostics` collect on
    /// every session attempt, so an off-LAN failure that only reproduces on
    /// a TestFlight build can still be captured and sent back. Shows the
    /// last session's TERMINAL line only (never the full text inline —
    /// that would make this row an unbounded-height wall of text); the full
    /// text is only surfaced via Share/Copy.
    private var videoDiagnosticsSection: some View {
        Section {
            Text(videoDiagnosticsSummary)
                .font(.footnote)
                .foregroundStyle(.secondary)

            if let videoDiagnosticsShareText {
                Button("Share log") {
                    shareRequest = ShareRequest.make(
                        text: videoDiagnosticsShareText, prefix: ShareLogFile.videoLogPrefix)
                    isShareFailed = shareRequest == nil
                }
                Button("Copy") {
                    UIPasteboard.general.string = videoDiagnosticsShareText
                }
            }

            if videoDiagnosticsText != nil || videoDiagnosticsHistoryText != nil {
                Button("Clear video logs", role: .destructive) {
                    isConfirmingClearVideoLogs = true
                }
            }
        } header: {
            Text("Video diagnostics")
        } footer: {
            Text("Captures ICE candidate types and the failure stage from recent door-camera video attempts (including pin/renewal history), so it can be shared for troubleshooting.")
        }
        .confirmationDialog(
            "Clear video logs?",
            isPresented: $isConfirmingClearVideoLogs,
            titleVisibility: .visible
        ) {
            Button("Clear video logs", role: .destructive) {
                clearVideoDiagnostics()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved door-camera diagnostics history from this device.")
        }
    }

    /// The last line of `videoDiagnosticsText` (the terminal "state:" or
    /// "terminal reason:" line — every session's log ends with one, per
    /// `DoorVideoSession`'s `state` `didSet` and `stop()`/
    /// `endDueToLiveness(reason:)`), or a placeholder if no session has ever
    /// run.
    private var videoDiagnosticsSummary: String {
        guard let videoDiagnosticsText, let lastLine = videoDiagnosticsText.split(separator: "\n").last else {
            return "No video session yet"
        }
        return String(lastLine)
    }

    /// The text actually shared/copied (bead gateopener-41m.20): the full
    /// rolling HISTORY (every recent session plus interleaved pin/
    /// coordinator events) when available, falling back to the last single
    /// session's log when the history is empty (e.g. immediately after
    /// `Clear video logs`/a fresh install, before any event/session has
    /// been recorded to the history stream). `nil` only when NEITHER has
    /// ever been recorded, matching the pre-existing "nothing to share yet"
    /// behavior.
    ///
    /// Prefixed with the app version/build and today's date, so a shared
    /// log is self-describing even once detached from this app's context.
    private var videoDiagnosticsShareText: String? {
        guard let body = videoDiagnosticsHistoryText ?? videoDiagnosticsText else { return nil }
        return "\(videoDiagnosticsSharePrefix)\n\n\(body)"
    }

    private static let shareDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// `GateOpener <version> (<build>) — <date>`, per this bead's STEP 5.
    private var videoDiagnosticsSharePrefix: String {
        "GateOpener \(appVersion) — \(Self.shareDateFormatter.string(from: Date()))"
    }

    /// Reloads `videoDiagnosticsText`/`videoDiagnosticsHistoryText` from the
    /// shared app-group defaults (falling back to `.standard`, matching
    /// `DoorVideoSession`'s own fallback — see `VideoDiagnostics
    /// .persist(to:)`'s call site).
    private func reloadVideoDiagnostics() {
        let defaults = SharedContainer.sharedDefaults() ?? .standard
        videoDiagnosticsText = VideoDiagnostics.loadLast(from: defaults)
        videoDiagnosticsHistoryText = VideoDiagnostics.loadHistory(from: defaults)
    }

    /// Clears BOTH the rolling history and the last-session key (bead
    /// gateopener-41m.20 STEP 5), then reloads so this view immediately
    /// reflects the empty state.
    private func clearVideoDiagnostics() {
        let defaults = SharedContainer.sharedDefaults() ?? .standard
        VideoDiagnostics.clearHistory(in: defaults)
        defaults.removeObject(forKey: VideoDiagnostics.defaultsKey)
        reloadVideoDiagnostics()
    }

    // MARK: - Diagnostics

    /// Bead gateopener-41m.3: entry point to `OpenHistoryView`, so the
    /// operator can see WHY an Action Button/widget/app open failed (and
    /// share the history) without needing to reproduce it live.
    private var diagnosticsSection: some View {
        Section {
            NavigationLink("Open history") {
                OpenHistoryView(journal: environment.openAttemptJournal)
            }
            #if DEBUG
            // Bead gateopener-1pm.1 SPIKE: the practical way to run
            // `MicProbe` on an already-installed real device, where
            // passing `--mic-probe` as a launch argument is impractical
            // (no Xcode/simctl attached). Compiled out of Release/App
            // Store builds entirely — matches every other DEBUG-only
            // affordance in this file. Result is logged via os.Logger AND
            // appended to the same video diagnostics history the "Share
            // log"/"Copy" buttons above already expose, so no separate UI
            // is needed to retrieve it.
            Button("Run mic probe") {
                Task { await MicProbe.run() }
            }
            #endif
        } header: {
            Text("Diagnostics")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            Link("View on GitHub", destination: Self.repositoryURL)
            Text(Self.disclaimerLine)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("About")
        }
    }
}

// MARK: - Short, human-readable error mapping (view-layer wrapper)
//
// `GateErrorMessage.short(for:)` (`Sources/GateOpenerCore/
// GateErrorMessage.swift`) is the single canonical mapping, including the
// `errSecInteractionNotAllowed` -> "Unlock iPhone to open the gate" case
// this Lock Screen toggle can hit (rewriting keychain items while the
// device is locked). Its generic fallback text ("Could not open the
// gate") is tailored to the gate-opening context, though, which is wrong
// here — this toggle updates a setting, not the gate — so this thin
// wrapper keeps the settings-specific fallback wording
// ("Could not update this setting") while still deferring to the shared
// mapping for the unlock-message case. This never surfaces a raw `Error`
// description (which could contain a status code or other implementation
// detail unsuitable for end-user display).
private func shortErrorMessage(for error: Error) -> String {
    let mapped = GateErrorMessage.short(for: error)
    guard error is KeychainError else {
        return "Could not update this setting"
    }
    return mapped == "Unlock iPhone to open the gate" ? mapped : "Could not update this setting"
}


// MARK: - Apple Watch section (bead gateopener-3d7.10)

/// One status row plus a "Send to Watch" button. Hidden when WatchConnectivity
/// is unsupported. Never shows credentials.
struct WatchSyncSection: View {
    var sync: WatchSync

    private var canSend: Bool {
        switch sync.status {
        case .pending, .sent, .failed: return true
        case .unsupported, .notPaired, .watchAppNotInstalled: return false
        }
    }

    var body: some View {
        if sync.status != .unsupported {
            Section {
                HStack {
                    Text("Status")
                    Spacer()
                    statusText
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("watchSyncStatus")
                }
                Button("Send to Watch") { sync.sendFromSettings() }
                    .disabled(!canSend)
                    .accessibilityIdentifier("watchSyncSendButton")
            } header: {
                Text("Apple Watch")
            }
        }
    }

    /// Row text for `.pending`: "Sending" only once the session is activated.
    static func pendingLine(sessionActivated: Bool) -> String {
        sessionActivated ? "Sending\u{2026}" : "Waiting for your watch\u{2026}"
    }

    @ViewBuilder
    private var statusText: some View {
        switch sync.status {
        case .unsupported: EmptyView()
        case .notPaired: Text("Not paired")
        case .watchAppNotInstalled: Text("Install GateOpener on your watch")
        case .pending: Text(Self.pendingLine(sessionActivated: sync.isSessionActivated))
        case .sent(let at): Text("Sent \(at, style: .relative) ago")
        case .failed(let message): Text("Failed: \(message)")
        }
    }
}

#if DEBUG
@MainActor
private final class PreviewWatchSession: WatchSessionProviding {
    var isSupported = true
    var isPaired = true
    var isWatchAppInstalled = true
    var activationState: WatchSessionActivation = .activated
    var onStateChange: (@MainActor () -> Void)?
    var onUserInfo: (@MainActor ([String: Any]) -> Void)?
    var fail = false
    struct PushError: LocalizedError { var errorDescription: String? { "Watch unreachable" } }
    func activate() {}
    func updateApplicationContext(_ context: [String: Any]) throws { if fail { throw PushError() } }
}

private final class PreviewCredentialStore: CredentialStoring, @unchecked Sendable {
    func saveCredentials(username: String, password: String) throws {}
    func loadCredentials() throws -> (username: String, password: String)? { ("preview", "preview") }
    func deleteCredentials() throws {}
    func saveTokens(_ tokens: TokenSet) throws {}
    func loadTokens() throws -> TokenSet? { nil }
    func deleteTokens() throws {}
}

@MainActor
private func previewSync(_ configure: (PreviewWatchSession) -> Void) -> WatchSync {
    let session = PreviewWatchSession()
    configure(session)
    let defaults = UserDefaults(suiteName: "WatchSyncPreview")!
    let store = PreviewCredentialStore()
    let sync = WatchSync(session: session, appSettings: AppSettings(defaults: defaults), credentialStore: store)
    sync.pushNow(reason: "preview")
    return sync
}

#Preview("Not paired") { Form { WatchSyncSection(sync: previewSync { $0.isPaired = false }) } }
#Preview("App not installed") { Form { WatchSyncSection(sync: previewSync { $0.isWatchAppInstalled = false }) } }
#Preview("Pending") { Form { WatchSyncSection(sync: previewSync { $0.activationState = .notActivated }) } }
#Preview("Waiting for session") { Form { WatchSyncSection(sync: previewSync { $0.activationState = .inactive }) } }
#Preview("Sent") { Form { WatchSyncSection(sync: previewSync { _ in }) } }
#Preview("Failed") { Form { WatchSyncSection(sync: previewSync { $0.fail = true }) } }
#Preview("Unsupported (hidden)") { Form { WatchSyncSection(sync: previewSync { $0.isSupported = false }) } }
#endif
