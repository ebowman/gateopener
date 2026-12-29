// Exact durations and counts are never sent; only these bucket labels are.

/// Closed set of duration bucket labels. Each range includes its lower bound
/// and excludes its upper bound, except that exactly 30s is `15-30s`.
public enum TelemetryDurationBucket: String, CaseIterable, Sendable {
    case underHalfSecond = "<0.5s"
    case halfToOne = "0.5-1s"
    case oneToTwo = "1-2s"
    case twoToFour = "2-4s"
    case fourToEight = "4-8s"
    case eightToFifteen = "8-15s"
    case fifteenToThirty = "15-30s"
    case overThirty = ">30s"
    case unknown

    /// Negative or NaN input is `unknown`; positive infinity is `>30s`.
    public init(seconds: Double) {
        if seconds.isNaN || seconds < 0 {
            self = .unknown
        } else if seconds < 0.5 {
            self = .underHalfSecond
        } else if seconds < 1 {
            self = .halfToOne
        } else if seconds < 2 {
            self = .oneToTwo
        } else if seconds < 4 {
            self = .twoToFour
        } else if seconds < 8 {
            self = .fourToEight
        } else if seconds < 15 {
            self = .eightToFifteen
        } else if seconds <= 30 {
            self = .fifteenToThirty
        } else {
            self = .overThirty
        }
    }
}

/// Closed set of count bucket labels.
public enum TelemetryCountBucket: String, CaseIterable, Sendable {
    case zero = "0"
    case one = "1"
    case two = "2"
    case three = "3"
    case fourToFive = "4-5"
    case sixToTen = "6-10"
    case overTen = ">10"
    case unknown

    /// Negative input is `unknown`.
    public init(_ count: Int) {
        switch count {
        case ..<0: self = .unknown
        case 0: self = .zero
        case 1: self = .one
        case 2: self = .two
        case 3: self = .three
        case 4...5: self = .fourToFive
        case 6...10: self = .sixToTen
        default: self = .overTen
        }
    }
}

public func durationBucket(seconds: Double) -> String {
    TelemetryDurationBucket(seconds: seconds).rawValue
}

public func countBucket(_ count: Int) -> String {
    TelemetryCountBucket(count).rawValue
}
