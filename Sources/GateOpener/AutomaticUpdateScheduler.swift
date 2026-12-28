import AppKit
import GateOpenerCore
import os

/// Runs `UpdateChecker.checkSilently()` on the schedule given by
/// `UpdateSchedulePolicy`: after an initial delay, then on a repeating tick,
/// and on wake from sleep (timers do not fire while asleep). Never shows
/// windows or activates the app; a found update is passed to
/// `postNotification` at most once per version.
@MainActor
final class AutomaticUpdateScheduler {
    private static let logger = Logger(subsystem: "com.gateopener", category: "update-scheduler")
    private static let toleranceFraction = 0.1

    private let settings: AppSettings
    private let postNotification: @MainActor (UpdateManifest) async -> Bool
    private var initialTimer: Timer?
    private var tickTimer: Timer?
    private var wakeObserver: (any NSObjectProtocol)?
    /// False until `initialDelay` has passed since `start()`, so that a wake
    /// notification cannot cause an earlier check.
    private var initialDelayElapsed = false
    private var isChecking = false

    /// - Parameter postNotification: returns whether the notification was
    ///   delivered.
    init(settings: AppSettings, postNotification: @escaping @MainActor (UpdateManifest) async -> Bool) {
        self.settings = settings
        self.postNotification = postNotification
    }

    /// Does nothing if already started.
    ///
    /// - Parameter atLaunch: true only for the app launch call; its first
    ///   evaluation then checks however recent the last check was.
    func start(atLaunch: Bool = false) {
        guard initialTimer == nil else { return }
        initialDelayElapsed = false

        initialTimer = makeTimer(interval: UpdateSchedulePolicy.initialDelay, repeats: false) { scheduler in
            scheduler.initialDelayElapsed = true
            scheduler.evaluate(isFirstEvaluationAfterLaunch: atLaunch)
        }
        tickTimer = makeTimer(interval: UpdateSchedulePolicy.recheckTick, repeats: true) { scheduler in
            scheduler.evaluate()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluate()
            }
        }
    }

    /// Cancels future evaluations. A check already in flight runs to its end.
    func stop() {
        initialTimer?.invalidate()
        initialTimer = nil
        tickTimer?.invalidate()
        tickTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

    private func makeTimer(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @MainActor @Sendable (AutomaticUpdateScheduler) -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] _ in
            // Added to the main run loop below, so this is the main thread.
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        timer.tolerance = interval * Self.toleranceFraction
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func evaluate(isFirstEvaluationAfterLaunch: Bool = false) {
        guard initialDelayElapsed, !isChecking,
              UpdateSchedulePolicy.shouldCheck(
                  now: Date(),
                  lastCheck: settings.lastUpdateCheckDate,
                  enabled: settings.automaticUpdateChecksEnabled,
                  interval: UpdateSchedulePolicy.defaultInterval,
                  isFirstEvaluationAfterLaunch: isFirstEvaluationAfterLaunch
              )
        else { return }

        // Set before the Task starts, so a burst of wake notifications
        // produces one check.
        isChecking = true
        Task {
            defer { isChecking = false }
            switch await UpdateChecker.checkSilently() {
            case .upToDate:
                Self.logger.notice("automatic check: up to date")
            case .updateAvailable(let manifest):
                Self.logger.notice("automatic check: update available \(manifest.latestVersion, privacy: .public)")
                await UpdateAnnouncement.notifyIfNeeded(manifest, settings: settings, post: postNotification)
            case .failed:
                // `UpdateChecker` logs the reason.
                Self.logger.notice("automatic check: failed")
            case .skippedBusy:
                break
            }
        }
    }
}
