import Foundation
import GateOpenerCore
import TelemetryDeck

/// Forwards signals to the TelemetryDeck SDK. The only file in this target
/// that imports the SDK.
struct TelemetryDeckSink: TelemetrySink {
    /// Counts initialisations, so that a delayed `terminate()` never shuts
    /// down a newer instance of the SDK.
    private final class Generation: @unchecked Sendable {
        static let shared = Generation()
        private let lock = NSLock()
        /// Guarded by `lock`.
        private var value = 0

        func advance() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }

        func isCurrent(_ other: Int) -> Bool {
            lock.withLock { value == other }
        }
    }

    private let config: TelemetryDeck.Config
    private let generation: Int

    /// Initialises the SDK. Call again only after `stop()`.
    private init(appID: String) {
        let config = TelemetryDeck.Config(appID: appID)
        #if DEBUG
        config.testMode = true
        #endif
        self.config = config
        generation = Generation.shared.advance()
        TelemetryDeck.initialize(config: config)
    }

    /// Blocks new signals at once, asks the SDK to send what it has (the
    /// opt-out signal), then shuts it down. The delay lets that send start and
    /// lets the SDK's own delayed start-up work (0.5 s) run while it still
    /// exists.
    func stop() {
        config.analyticsDisabled = true
        TelemetryDeck.requestImmediateSync()
        let stopped = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if Generation.shared.isCurrent(stopped) {
                TelemetryDeck.terminate()
            }
        }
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
