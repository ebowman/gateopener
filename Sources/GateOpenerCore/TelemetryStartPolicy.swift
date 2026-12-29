/// Pure decision for whether an app may initialise the telemetry SDK.
public enum TelemetryStartPolicy {
    /// The only bundle that may report to TelemetryDeck on macOS.
    public static let macBundleIdentifier = "ie.boboco.GateOpener"
    /// The only bundle that may report as the iOS app. Its widget extension
    /// has its own identifier and so never initialises.
    public static let iOSBundleIdentifier = "ie.boboco.GateOpener"
    /// The only bundle that may report as the watch app (not its widget
    /// extension).
    public static let watchBundleIdentifier = "ie.boboco.GateOpener.watchkitapp"

    /// Whether this process is a test, mock, self-test or verification run.
    ///
    /// - Parameter isXCTestLoaded: Whether the XCTest runtime is present in
    ///   the process.
    public static func isTestRun(environment: [String: String], isXCTestLoaded: Bool) -> Bool {
        let modes = ["GATEOPENER_MOCK", "GATEOPENER_MOCK_SELFTEST", "GATEOPENER_VERIFY_DOOR_VIDEO"]
        return isXCTestLoaded
            || environment["XCTestConfigurationFilePath"] != nil
            || modes.contains { environment[$0] == "1" }
    }

    /// Whether the user's choice permits reporting. A watch does not know that
    /// choice until the phone has provisioned it (`provisioningReceived`);
    /// until then signals are dropped, never queued.
    public static func userAllows(
        telemetryEnabled: Bool,
        isWatch: Bool,
        provisioningReceived: Bool
    ) -> Bool {
        telemetryEnabled && (!isWatch || provisioningReceived)
    }

    /// True only for the real installed app, with an app id, outside test
    /// runs, while the user has not opted out. The watch app also needs
    /// `provisioningReceived`.
    ///
    /// - Parameter expectedBundleIdentifier: The identifier of the app that
    ///   is asking; defaults to the Mac app's.
    public static func shouldInitialise(
        appID: String,
        bundleIdentifier: String?,
        expectedBundleIdentifier: String = macBundleIdentifier,
        isTestRun: Bool,
        telemetryEnabled: Bool,
        provisioningReceived: Bool = false
    ) -> Bool {
        !appID.isEmpty
            && bundleIdentifier == expectedBundleIdentifier
            && !isTestRun
            && userAllows(
                telemetryEnabled: telemetryEnabled,
                isWatch: expectedBundleIdentifier == watchBundleIdentifier,
                provisioningReceived: provisioningReceived
            )
    }
}
