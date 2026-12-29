/// Destination for telemetry signals. Each app target supplies an adapter;
/// `GateOpenerCore` has no SDK dependency.
public protocol TelemetrySink: Sendable {
    func send(_ signal: TelemetrySignal)
    /// Stops the underlying SDK; nothing more may be sent by this sink.
    func stop()
}

extension TelemetrySink {
    public func stop() {}
}

/// A sink that drops every signal.
public struct NoopTelemetrySink: TelemetrySink {
    public init() {}
    public func send(_ signal: TelemetrySignal) {}
}

/// The only route by which signals reach a sink. Drops everything while the
/// user has opted out.
public final class TelemetryRecorder: Sendable {
    private let sink: any TelemetrySink
    private let isEnabled: @Sendable () -> Bool

    /// - Parameter isEnabled: Asked on every `record(_:)`, so a change of the
    ///   opt-out setting takes effect immediately.
    public init(sink: any TelemetrySink, isEnabled: @escaping @Sendable () -> Bool) {
        self.sink = sink
        self.isEnabled = isEnabled
    }

    public func record(_ signal: TelemetrySignal) {
        guard isEnabled() else { return }
        sink.send(signal)
    }
}
