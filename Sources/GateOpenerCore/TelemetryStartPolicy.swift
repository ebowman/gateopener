/// Pure decision for whether an app may initialise the telemetry SDK.
public enum TelemetryStartPolicy {
    /// The only bundle that may report to TelemetryDeck on macOS.
    public static let macBundleIdentifier = "ie.boboco.GateOpener"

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

    /// True only for the real installed app, with an app id, outside test
    /// runs, while the user has not opted out.
    public static func shouldInitialise(
        appID: String,
        bundleIdentifier: String?,
        isTestRun: Bool,
        telemetryEnabled: Bool
    ) -> Bool {
        !appID.isEmpty
            && bundleIdentifier == macBundleIdentifier
            && !isTestRun
            && telemetryEnabled
    }
}
