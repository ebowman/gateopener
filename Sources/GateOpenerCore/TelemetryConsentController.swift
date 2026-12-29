import Foundation

/// The "Share anonymous usage data" toggle, shared by the iOS and Mac apps.
/// Owns the order in which the opt-out is recorded, persisted and applied to
/// the SDK. Call from the main thread.
public struct TelemetryConsentController: Sendable {
    public static let toggleTitle = "Share anonymous usage data"
    public static let footer =
        "Helps improve GateOpener. No names, addresses, gate details or video are ever sent."
    public static let documentationLinkTitle = "What is collected"
    public static let documentationURL =
        URL(string: "https://github.com/ebowman/gateopener/blob/main/docs/telemetry.md")!

    private let settings: AppSettings
    private let recorder: TelemetryRecorder?
    private let sink: DeferredTelemetrySink?

    public init(settings: AppSettings, recorder: TelemetryRecorder?, sink: DeferredTelemetrySink?) {
        self.settings = settings
        self.recorder = recorder
        self.sink = sink
    }

    public var isEnabled: Bool { settings.telemetryEnabled }

    /// Does nothing if the setting already has this value.
    ///
    /// Off: records `value=off` while still enabled, persists, then stops the
    /// SDK. On: persists, starts the SDK if allowed, then records `value=on`.
    public func setEnabled(_ enabled: Bool) {
        guard enabled != settings.telemetryEnabled else { return }
        if enabled {
            settings.telemetryEnabled = true
            sink?.startIfAllowed()
            recorder?.record(.settingsChanged(setting: .telemetry, value: .on))
        } else {
            recorder?.record(.settingsChanged(setting: .telemetry, value: .off))
            settings.telemetryEnabled = false
            sink?.stop()
        }
    }
}
