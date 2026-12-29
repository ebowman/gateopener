import Foundation

// The `GateOpener.gate.open` signal: one per user press. `OpenPressTally.finish`
// is the only place a `FinishedOpenPress` is built from a live press;
// `GateController` (direct presses) and `OpenGateFlow` (intent presses) call it.
// PRIVACY: closed enum values and bucket labels only.

extension TelemetryOpenSource {
    /// The source of an `OpenGateIntent` press, told apart only by where it
    /// runs. On the watch, Siri and the Action button run in the app and count
    /// as `watch`; the Smart Stack button and control run in the extension.
    public static func intent(onWatch: Bool, inExtension: Bool) -> TelemetryOpenSource {
        if onWatch { return inExtension ? .watchComplication : .watch }
        return inExtension ? .widget : .shortcut
    }
}

/// One finished press, exactly what the signal carries.
public struct FinishedOpenPress: Equatable, Sendable {
    public let source: TelemetryOpenSource
    public let outcome: TelemetryOutcome
    public let errorCategory: TelemetryErrorCategory
    public let attempts: TelemetryCountBucket
    public let duration: TelemetryDurationBucket
    public let network: TelemetryNetwork

    public init(
        source: TelemetryOpenSource,
        outcome: TelemetryOutcome,
        errorCategory: TelemetryErrorCategory,
        attempts: TelemetryCountBucket,
        duration: TelemetryDurationBucket,
        network: TelemetryNetwork
    ) {
        self.source = source
        self.outcome = outcome
        self.errorCategory = errorCategory
        self.attempts = attempts
        self.duration = duration
        self.network = network
    }

    public var signal: TelemetrySignal {
        .gateOpen(
            source: source, outcome: outcome, errorCategory: errorCategory,
            attempts: attempts, duration: duration, network: network
        )
    }

    /// Rebuilds a press from stored raw values; `nil` unless every value is a
    /// case of its closed enum, so a tampered file cannot inject free text.
    init?(fields: [String: String]) {
        guard let source = fields["source"].flatMap(TelemetryOpenSource.init(rawValue:)),
              let outcome = fields["outcome"].flatMap(TelemetryOutcome.init(rawValue:)),
              let errorCategory = fields["errorCategory"].flatMap(TelemetryErrorCategory.init(rawValue:)),
              let attempts = fields["attempts"].flatMap(TelemetryCountBucket.init(rawValue:)),
              let duration = fields["duration"].flatMap(TelemetryDurationBucket.init(rawValue:)),
              let network = fields["network"].flatMap(TelemetryNetwork.init(rawValue:))
        else { return nil }
        self.init(
            source: source, outcome: outcome, errorCategory: errorCategory,
            attempts: attempts, duration: duration, network: network
        )
    }
}

/// Where a finished press goes: a `TelemetryRecorder`, or the extension queue.
public typealias OpenPressReporter = @Sendable (FinishedOpenPress) -> Void

/// A `ReachabilityProviding` that also knows the current interface type.
public protocol TelemetryNetworkProviding {
    var telemetryNetwork: TelemetryNetwork { get }
}

/// Collects what happens during one press and reports it once.
public final class OpenPressTally: @unchecked Sendable {
    private let source: TelemetryOpenSource
    private let startedAt: Date
    private let now: @Sendable () -> Date
    private let network: @Sendable () -> TelemetryNetwork
    private let report: OpenPressReporter

    private let lock = NSLock()
    private var httpAttempts = 0
    private var lastCategory: TelemetryErrorCategory?
    private var attemptRecorded = false
    private var started = false
    private var joined = false
    private var finished = false

    public init(
        source: TelemetryOpenSource,
        startedAt: Date = Date(),
        now: @escaping @Sendable () -> Date = { Date() },
        network: @escaping @Sendable () -> TelemetryNetwork = { .unknown },
        report: @escaping OpenPressReporter
    ) {
        self.source = source
        self.startedAt = startedAt
        self.now = now
        self.network = network
        self.report = report
    }

    /// The press started an open of its own.
    func noteOpenStarted() {
        lock.withLock {
            started = true
            attemptRecorded = false
        }
    }

    /// The press found an open already in flight. If that happens before the
    /// press ever opened on its own, it is a duplicate and reports nothing.
    func noteJoined() {
        lock.withLock {
            if !started { joined = true }
        }
    }

    /// One primary (not confirmation) send was issued.
    func noteSendStarted() {
        lock.withLock { httpAttempts += 1 }
    }

    /// One primary (not confirmation) send's outcome.
    func noteAttempt(_ outcome: OpenAttemptOutcome) {
        lock.withLock {
            lastCategory = TelemetryMapping.errorCategory(for: outcome)
            attemptRecorded = true
        }
    }

    /// The error an open ended with; ignored if an attempt record already
    /// described that open.
    func noteError(_ error: any Error) {
        lock.withLock {
            if !attemptRecorded { lastCategory = TelemetryMapping.errorCategory(forOpenError: error) }
        }
    }

    /// Reports the press; only the first call does anything.
    ///
    /// - Parameter errorCategory: Overrides what the attempts say (e.g.
    ///   `.offline` when the press gave up waiting for a network).
    /// - Parameter endedAt: When the result was known, for a caller that
    ///   reports later; `nil` means now.
    func finish(
        _ outcome: TelemetryOutcome,
        errorCategory: TelemetryErrorCategory? = nil,
        endedAt: Date? = nil
    ) {
        let snapshot: (attempts: Int, last: TelemetryErrorCategory?)? = lock.withLock {
            guard !finished, !joined else { return nil }
            finished = true
            return (httpAttempts, lastCategory)
        }
        guard let snapshot else { return }
        let category: TelemetryErrorCategory
        if outcome == .failure {
            let observed = snapshot.last == TelemetryErrorCategory.none ? nil : snapshot.last
            category = errorCategory ?? observed ?? .other
        } else {
            category = .none
        }
        report(FinishedOpenPress(
            source: source,
            outcome: outcome,
            errorCategory: category,
            attempts: TelemetryCountBucket(snapshot.attempts),
            duration: TelemetryDurationBucket(seconds: (endedAt ?? now()).timeIntervalSince(startedAt)),
            network: network()
        ))
    }
}
