import Foundation
import GateOpenerCore
import TelemetryDeck

/// Forwards signals to the TelemetryDeck SDK. The only file in this target
/// that imports the SDK.
struct TelemetryDeckSink: TelemetrySink {
    /// Initialises the SDK. Call at most once per process.
    private init(appID: String) {
        let config = TelemetryDeck.Config(appID: appID)
        #if DEBUG
        config.testMode = true
        #endif
        TelemetryDeck.initialize(config: config)
    }

    func send(_ signal: TelemetrySignal) {
        TelemetryDeck.signal(signal.name, parameters: signal.parameters)
    }

    /// A sink that initialises the SDK only when `TelemetryStartPolicy`
    /// allows it.
    static func makeDeferred(settings: AppSettings) -> DeferredTelemetrySink {
        let appID = TelemetryConfig.appID
        return DeferredTelemetrySink(
            isAllowed: {
                TelemetryStartPolicy.shouldInitialise(
                    appID: appID,
                    bundleIdentifier: Bundle.main.bundleIdentifier,
                    isTestRun: TelemetryStartPolicy.isTestRun(
                        environment: ProcessInfo.processInfo.environment,
                        isXCTestLoaded: NSClassFromString("XCTestCase") != nil
                    ),
                    telemetryEnabled: settings.telemetryEnabled
                )
            },
            makeSink: { TelemetryDeckSink(appID: appID) }
        )
    }
}
