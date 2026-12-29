import AppKit
import Foundation
import GateOpenerCore
import os

/// Drives update checking and installing, for both the status menu's update
/// item and `AutomaticUpdateScheduler`: fetch the manifest, compare versions,
/// verify a candidate DMG, and (only on explicit user confirmation) hand off
/// to `UpdateInstallerRunner` for the irreversible swap.
///
/// Deliberately plain: an `NSAlert` per state (checking is implicit/none,
/// up-to-date, update-available-with-confirm, error) and nothing else. No
/// custom UTI, no `CFBundleDocumentTypes`, no `NSOpenPanel`, no "it's been N
/// days" nag — all dropped per the bead brief. This app's repository is
/// public, so there is no reason for anything more elaborate than
/// URLSession-GET-the-manifest-and-DMG.
///
/// Two kinds of entry point:
/// - `checkSilently()` never activates the app, shows an alert, or touches a
///   window, so it cannot disturb `OverlayWindowController`'s never-activates
///   guarantee.
/// - `checkForUpdates()` and `promptToInstall(manifest:)` activate the app
///   (`NSApp.activate`) to show alerts, so they must only be called in
///   response to a deliberate user click, never from a timer.
///
/// Only one check or prompt runs at a time. While one is in progress,
/// `checkSilently()` returns `.skippedBusy` at once without fetching, and the
/// interactive entry points start nothing and only activate the app, which
/// brings any alert already on screen forward. The exception is a silent
/// check: `checkForUpdates()` and `promptToInstall(manifest:)` wait for it and
/// then present.
@MainActor
enum UpdateChecker {
    private static let logger = Logger(subsystem: "com.gateopener", category: "update-checker")

    /// The latest known available update, written by every check.
    static let availableUpdateStore = AvailableUpdateStore()

    /// Up while a user-requested alert or download is showing.
    nonisolated static let interactiveUI = InteractiveUIFlag()

    private static let runner = UpdateCheckRunner(settings: AppSettings(), store: availableUpdateStore)

    /// Set once by `AppDelegate`; records checks and failed installs.
    static var telemetryRecorder: TelemetryRecorder? {
        didSet { runner.telemetryRecorder = telemetryRecorder }
    }

    /// Checks without any UI.
    static func checkSilently() async -> UpdateCheckOutcome {
        let outcome = await runner.checkSilently(currentVersion: bundleVersion())
        logFailure(outcome)
        return outcome
    }

    /// Entry point for the "Check for Updates…" menu item.
    static func checkForUpdates() {
        let currentVersion = bundleVersion()
        let started = runner.startManualCheck(currentVersion: currentVersion) { outcome in
            await present(outcome, currentVersion: currentVersion)
        }
        if !started {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Offers to install an already-known update, without refetching. If a
    /// silent check is in flight, waits for it first.
    static func promptToInstall(manifest: UpdateManifest) {
        let currentVersion = bundleVersion()
        let started = runner.startInstallPrompt(manifest: manifest) { outcome in
            await present(outcome, currentVersion: currentVersion)
        }
        if !started {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// The user asked for the update (menu item or notification click):
    /// prompts for the known one, or checks if none is known.
    static func showAvailableUpdate() {
        if let manifest = availableUpdateStore.manifest {
            promptToInstall(manifest: manifest)
        } else {
            checkForUpdates()
        }
    }

    private static func present(_ outcome: UpdateCheckOutcome, currentVersion: String) async {
        interactiveUI.begin()
        defer { interactiveUI.end() }
        logFailure(outcome)

        switch outcome {
        case .failed(let message):
            presentError(message: message)
        case .upToDate:
            presentUpToDate()
        case .updateAvailable(let manifest):
            await offerInstall(manifest: manifest, currentVersion: currentVersion)
        case .skippedBusy:
            break  // Not produced by a manual check.
        }
    }

    private static func offerInstall(manifest: UpdateManifest, currentVersion: String) async {
        let shouldInstall = presentUpdateAvailable(manifest: manifest, currentVersion: currentVersion)
        guard shouldInstall else { return }
        await downloadVerifyAndInstall(manifest: manifest)
    }

    private static func bundleVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private static func logFailure(_ outcome: UpdateCheckOutcome) {
        if case .failed(let message) = outcome {
            logger.error("update check failed: \(message, privacy: .public)")
        }
    }

    /// Downloads the DMG, verifies it (the security boundary — see
    /// `UpdateInstaller.verify`), and only on success hands off to
    /// `UpdateInstallerRunner.launchSwap(dmgURL:)`.
    ///
    /// ORDER OF OPERATIONS IS THE SAFETY PROPERTY (see bead brief): download
    /// failures and verification failures both throw/return BEFORE anything
    /// destructive is attempted, and in both cases the app is left
    /// completely untouched. A failed verification also deletes the
    /// downloaded temp file, so a bad artifact never lingers on disk under
    /// the pretense of being a legitimate update.
    private static func downloadVerifyAndInstall(manifest: UpdateManifest) async {
        let dmgURL: URL
        do {
            dmgURL = try await UpdateFetcher.downloadDMG(manifest: manifest)
        } catch {
            recordInstallFailed()
            presentError(message: "Could not download the update: \(UpdateCheckOutcome.describe(error))")
            return
        }

        do {
            try UpdateInstaller.verify(dmgURL: dmgURL, manifest: manifest)
        } catch {
            // Verification failed: delete the temp download and leave the
            // app completely untouched. Nothing destructive may run on an
            // unverified artifact.
            try? FileManager.default.removeItem(at: dmgURL)
            logger.error("update verification failed: \(String(describing: error), privacy: .public)")
            recordInstallFailed()
            presentError(message: "The downloaded update could not be verified and was discarded. GateOpener has not been changed.")
            return
        }

        do {
            try UpdateInstallerRunner.launchSwap(dmgURL: dmgURL)
            // launchSwap calls NSApp.terminate(nil) on success; execution
            // does not meaningfully continue past this point.
        } catch {
            logger.error("update swap launch failed: \(String(describing: error), privacy: .public)")
            recordInstallFailed()
            presentError(message: "Could not start the update installer. GateOpener has not been changed.")
        }
    }

    private static func recordInstallFailed() {
        telemetryRecorder?.record(.updateInstall(outcome: .installFailed))
    }

    // MARK: - Alerts

    private static func presentUpToDate() {
        let alert = NSAlert()
        alert.messageText = "You're up to date"
        alert.informativeText = "GateOpener \(currentVersionString()) is the latest version."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Shows the "a newer version is available" confirmation alert.
    /// Returns `true` if the user chose to install, `false` if they
    /// cancelled.
    private static func presentUpdateAvailable(manifest: UpdateManifest, currentVersion: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "GateOpener \(manifest.latestVersion) is available"
        var info = "You have \(currentVersion)."
        if !manifest.notes.isEmpty {
            info += "\n\n\(manifest.notes)"
        }
        alert.informativeText = info
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return response == .alertFirstButtonReturn
    }

    private static func presentError(message: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't Check for Updates"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func currentVersionString() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }
}
