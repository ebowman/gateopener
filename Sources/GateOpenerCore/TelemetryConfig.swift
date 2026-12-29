/// Static configuration for telemetry.
public enum TelemetryConfig {
    /// The TelemetryDeck app id (not a secret; supplied by the owner). While
    /// it is empty, the app adapters do not initialise the SDK. Test runs and
    /// builds with an unexpected bundle id never start it either.
    public static let appID: String = "9FE22823-B7B8-43B3-9A58-26CADC519A25"
}
