import AppKit
import GateOpenerCore
import os

/// Guarantees that only one process with this app's bundle identifier runs
/// (bead gateopener-cmn): the most recently launched copy wins. The decision
/// itself is `SingleInstancePolicy`; this type gathers the running instances
/// and carries the decision out.
@MainActor
enum SingleInstanceGuard {
    private static let logger = Logger(subsystem: "com.gateopener", category: "single-instance")

    /// How long older instances get to quit before being force-terminated.
    private static let terminateBound: TimeInterval = 3
    /// How long to wait for a force-terminated process to actually disappear.
    private static let forceTerminateBound: TimeInterval = 1

    /// Must be called before anything else at launch. Does not return if a
    /// newer instance exists. Otherwise returns only once every older
    /// instance has exited (or both bounds above have expired), so the caller
    /// can safely register the global hotkey and status item.
    static func enforce() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            logger.notice("no bundle identifier (unbundled binary); single-instance guard skipped")
            return
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfLaunchDate = NSRunningApplication.current.launchDate ?? Date()
        let others = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.processIdentifier != selfPID && $0.processIdentifier > 0 && !$0.isTerminated }
        let instances = others.map {
            SingleInstancePolicy.Instance(pid: $0.processIdentifier, launchDate: $0.launchDate)
        }

        switch SingleInstancePolicy.decide(selfPID: selfPID, selfLaunchDate: selfLaunchDate, others: instances) {
        case .yield:
            let winner = others
                .max { ($0.launchDate ?? .distantPast, $0.processIdentifier) < ($1.launchDate ?? .distantPast, $1.processIdentifier) }
            let winnerDescription = winner.map(describe) ?? "unknown"
            logger.notice("newer instance is running (\(winnerDescription, privacy: .public)); pid \(selfPID) exiting")
            // `exit`, not `NSApp.terminate`: `exit` cannot be deferred or
            // cancelled and never returns, so none of the rest of startup can
            // run. Nothing has been acquired yet that would need tearing down.
            exit(0)

        case .proceed(let pids):
            let targets = others.filter { pids.contains($0.processIdentifier) }
            guard !targets.isEmpty else { return }
            terminate(targets)
        }
    }

    private static func terminate(_ targets: [NSRunningApplication]) {
        // Captured up front: the bundle details may not be readable once the
        // process has gone.
        let descriptions = Dictionary(
            targets.map { ($0.processIdentifier, describe($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        func description(of app: NSRunningApplication) -> String {
            descriptions[app.processIdentifier] ?? "unknown"
        }

        for app in targets {
            let sent = app.terminate()
            logger.notice("asked older instance to quit (\(description(of: app), privacy: .public)); request sent: \(sent)")
        }

        let survivors = waitForExit(of: targets, timeout: terminateBound)
        for app in survivors {
            let sent = app.forceTerminate()
            logger.notice("older instance did not quit in time; force-terminating (\(description(of: app), privacy: .public)); request sent: \(sent)")
        }

        let stuck = waitForExit(of: survivors, timeout: forceTerminateBound)
        for app in stuck {
            logger.error("older instance is still running; continuing startup anyway (\(description(of: app), privacy: .public))")
        }
        for app in targets where app.isTerminated {
            logger.notice("older instance exited (\(description(of: app), privacy: .public))")
        }
    }

    /// Spins the main run loop until every app has terminated or `timeout`
    /// expires, and returns those still running. The run loop (rather than a
    /// sleep) is required: `NSRunningApplication.isTerminated` is only updated
    /// while the main run loop runs.
    private static func waitForExit(
        of apps: [NSRunningApplication],
        timeout: TimeInterval
    ) -> [NSRunningApplication] {
        let deadline = Date().addingTimeInterval(timeout)
        var alive = apps.filter { !$0.isTerminated }
        while !alive.isEmpty, Date() < deadline {
            RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.05)))
            alive = alive.filter { !$0.isTerminated }
        }
        return alive
    }

    /// pid, bundle path and version of another instance, for the log.
    private static func describe(_ app: NSRunningApplication) -> String {
        let path = app.bundleURL?.path ?? "unknown"
        // Read from disk directly: `Bundle(url:)` caches and may describe a
        // bundle that has since been replaced.
        let info = app.bundleURL.flatMap {
            NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist"))
        }
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        return "pid \(app.processIdentifier), path \(path), version \(version) (\(build))"
    }
}
