import Foundation

/// A sink that drops every signal until `startIfAllowed()` succeeds in
/// creating the real one, so an opted-out app never initialises its SDK.
public final class DeferredTelemetrySink: TelemetrySink, @unchecked Sendable {
    private let isAllowed: @Sendable () -> Bool
    private let makeSink: @Sendable () -> any TelemetrySink
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var sink: (any TelemetrySink)?

    /// - Parameters:
    ///   - isAllowed: Asked on every `startIfAllowed()` until the sink exists.
    ///   - makeSink: Creates (and initialises) the real sink; called at most
    ///     once. Must not call back into this object.
    public init(
        isAllowed: @escaping @Sendable () -> Bool,
        makeSink: @escaping @Sendable () -> any TelemetrySink
    ) {
        self.isAllowed = isAllowed
        self.makeSink = makeSink
    }

    /// Creates the real sink if that is allowed now and it does not exist
    /// yet. Safe to call repeatedly.
    public func startIfAllowed() {
        lock.lock()
        defer { lock.unlock() }
        guard sink == nil, isAllowed() else { return }
        sink = makeSink()
    }

    public func send(_ signal: TelemetrySignal) {
        lock.lock()
        let current = sink
        lock.unlock()
        current?.send(signal)
    }
}
