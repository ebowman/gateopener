import Foundation

// Accumulates one video (or, later, call) session and reports it once.
// PRIVACY: everything stored and reported is a closed enum value or a time
// used only to pick a bucket label.

/// Why a session finished. Only `.failed` carries an error category.
public enum VideoSessionEnd: Equatable, Sendable {
    case userClosed
    case hardTimeout
    case doorEnded
    case superseded
    case failed(TelemetryErrorCategory)

    public var telemetryEnd: TelemetryVideoEnd {
        switch self {
        case .userClosed: return .userClosed
        case .hardTimeout: return .hardTimeout
        case .doorEnded: return .doorEnded
        case .superseded: return .superseded
        case .failed: return .failed
        }
    }

    public var errorCategory: TelemetryErrorCategory {
        switch self {
        case .userClosed, .hardTimeout, .doorEnded, .superseded: return .none
        case .failed(let category): return category
        }
    }
}

/// Counts consecutive view attempts since the last one that got a first
/// frame, for the life of the app process.
public final class VideoAttemptCounter: @unchecked Sendable {
    public static let shared = VideoAttemptCounter()

    private let lock = NSLock()
    private var attempts = 0

    public init() {}

    /// The number of the attempt now starting (1 for the first).
    public func begin() -> Int {
        lock.lock()
        defer { lock.unlock() }
        attempts += 1
        return attempts
    }

    public func succeeded() {
        lock.lock()
        defer { lock.unlock() }
        attempts = 0
    }
}

/// One finished session.
public struct FinishedVideoSession: Equatable, Sendable {
    public let end: VideoSessionEnd
    /// Start to first frame; `nil` if no frame arrived.
    public let firstFrame: TelemetryDurationBucket?
    /// First frame to end; `nil` if no frame arrived.
    public let streamed: TelemetryDurationBucket?
    /// Start to end.
    public let duration: TelemetryDurationBucket
    /// Total time spent in door-busy waits; `nil` if there were none.
    public let cooldownWait: TelemetryDurationBucket?
    public let pair: TelemetryPairType
    public let network: TelemetryNetwork
    public let attempt: TelemetryCountBucket
    public let stun: TelemetryStunSource

    /// The `GateOpener.video.session` signal (view sessions only).
    public var viewSignal: TelemetrySignal {
        .videoSession(
            firstFrame: firstFrame, end: end.telemetryEnd, errorCategory: end.errorCategory,
            streamed: streamed, pair: pair, network: network, attempt: attempt,
            cooldownWait: cooldownWait, stun: stun
        )
    }
}

/// Fed by a session with typed events; creating it is the "started" event.
/// Reports exactly once, on the first `ended(_:)`; later events are ignored.
/// A tally released without `ended(_:)` reports nothing.
@MainActor
public final class VideoSessionTally {
    /// A media stall this long after the first frame is the door's normal
    /// ~30s cut, reported as `doorEnded`; an earlier one is a failure.
    public static let doorCutStreamingThreshold: TimeInterval = 25

    private let now: () -> Date
    private let report: (FinishedVideoSession) -> Void
    private let attemptCounter: VideoAttemptCounter?
    private let attempt: Int
    private let startedAt: Date

    private var network: TelemetryNetwork = .unknown
    private var stun: TelemetryStunSource = .none
    private var pair: TelemetryPairType = .unknown
    private var firstFrameAt: Date?
    private var cooldownStartedAt: Date?
    private var cooldownTotal: TimeInterval?
    private var finished = false
    /// Not part of any signal yet; for the call session signal.
    public private(set) var wasOfferSent = false

    public init(
        attemptCounter: VideoAttemptCounter?,
        now: @escaping () -> Date = Date.init,
        report: @escaping (FinishedVideoSession) -> Void
    ) {
        self.now = now
        self.report = report
        self.attemptCounter = attemptCounter
        self.attempt = attemptCounter?.begin() ?? 1
        self.startedAt = now()
    }

    public func networkKnown(_ network: TelemetryNetwork) {
        guard !finished else { return }
        self.network = network
    }

    public func cooldownBegan() {
        guard !finished, cooldownStartedAt == nil else { return }
        cooldownStartedAt = now()
    }

    public func cooldownEnded() {
        guard !finished, let cooldownStartedAt else { return }
        cooldownTotal = (cooldownTotal ?? 0) + now().timeIntervalSince(cooldownStartedAt)
        self.cooldownStartedAt = nil
    }

    public func stunResolved(_ source: TelemetryStunSource) {
        guard !finished else { return }
        stun = source
    }

    public func offerSent() {
        guard !finished else { return }
        wasOfferSent = true
    }

    public func firstFrame() {
        guard !finished, firstFrameAt == nil else { return }
        firstFrameAt = now()
        attemptCounter?.succeeded()
    }

    public func pairSelected(_ pair: TelemetryPairType) {
        guard !finished else { return }
        self.pair = pair
    }

    public func ended(_ end: VideoSessionEnd) {
        guard !finished else { return }
        // A wait still running when the session ends counts up to now.
        cooldownEnded()
        finished = true
        let endedAt = now()
        func bucket(_ from: Date, _ to: Date) -> TelemetryDurationBucket {
            TelemetryDurationBucket(seconds: to.timeIntervalSince(from))
        }
        var reportedEnd = end
        if end == .failed(.mediaStall), let firstFrameAt,
           endedAt.timeIntervalSince(firstFrameAt) >= Self.doorCutStreamingThreshold {
            reportedEnd = .doorEnded
        }
        report(FinishedVideoSession(
            end: reportedEnd,
            firstFrame: firstFrameAt.map { bucket(startedAt, $0) },
            streamed: firstFrameAt.map { bucket($0, endedAt) },
            duration: bucket(startedAt, endedAt),
            cooldownWait: cooldownTotal.map { TelemetryDurationBucket(seconds: $0) },
            pair: pair,
            network: network,
            attempt: TelemetryCountBucket(attempt),
            stun: stun
        ))
    }
}
