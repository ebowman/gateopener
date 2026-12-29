/// Static configuration for telemetry.
public enum TelemetryConfig {
    /// The TelemetryDeck app id (not a secret; supplied by the owner). While
    /// it is empty, the app adapters do not initialise the SDK.
    public static let appID: String = ""
}
