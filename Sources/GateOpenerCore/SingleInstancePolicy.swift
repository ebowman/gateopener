import Foundation

/// Pure policy behind the macOS app's single-instance guard: when several
/// processes share the app's bundle identifier, the most recently launched
/// one wins. Pure Foundation (no AppKit), since this target is also built for
/// iOS and watchOS.
///
/// Every instance applies the same total order to the same data, so two
/// copies started at the same moment reach complementary decisions: one
/// proceeds (terminating the other) and the other yields.
public enum SingleInstancePolicy {

    /// One running process of the app. `launchDate` is `nil` when the system
    /// does not know it.
    public struct Instance: Sendable, Equatable {
        public let pid: Int32
        public let launchDate: Date?

        public init(pid: Int32, launchDate: Date?) {
            self.pid = pid
            self.launchDate = launchDate
        }
    }

    public enum Decision: Sendable, Equatable {
        /// Keep running, after terminating these pids (ascending order).
        case proceed(terminate: [Int32])
        /// A newer instance exists: this process must exit.
        case yield
    }

    /// Ordering: the later `launchDate` wins; equal dates are decided by the
    /// higher pid. Another instance with a `nil` `launchDate` is treated as
    /// older than this one. Entries in `others` carrying `selfPID` are
    /// ignored.
    public static func decide(
        selfPID: Int32,
        selfLaunchDate: Date,
        others: [Instance]
    ) -> Decision {
        let others = others.filter { $0.pid != selfPID }

        let outranked = others.contains { other in
            guard let launchDate = other.launchDate else { return false }
            if launchDate == selfLaunchDate {
                return other.pid > selfPID
            }
            return launchDate > selfLaunchDate
        }

        if outranked {
            return .yield
        }
        return .proceed(terminate: others.map(\.pid).sorted())
    }
}
