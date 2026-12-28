import Foundation
import os

/// Decides what a response to one of the app's notifications does.
public enum NotificationClickPolicy {
    public static let retryActionIdentifier = "com.gateopener.retry"
    public static let failureCategoryIdentifier = "com.gateopener.gateFailure"
    public static let updateCategoryIdentifier = "com.gateopener.updateAvailable"

    public enum Action: Equatable, Sendable {
        /// Open the gate again.
        case retry
        /// Show the available update.
        case showUpdate
        /// Only activate the app; update UI is already up.
        case bringAppForward
        case ignore
    }

    /// - Parameters:
    ///   - isDefaultAction: the notification itself was clicked, rather than
    ///     one of its action buttons.
    ///   - retryArmed: this process has handled a gate failure of its own.
    ///   - updateUIUp: an update alert or download was up when the response
    ///     arrived.
    public static func action(
        actionIdentifier: String,
        isDefaultAction: Bool,
        categoryIdentifier: String,
        retryArmed: Bool,
        updateUIUp: Bool
    ) -> Action {
        switch categoryIdentifier {
        case failureCategoryIdentifier:
            // Gate safety: the delegate is attached at launch for update
            // clicks, so a failure notification left over from an earlier
            // run reaches it. Its "Retry" must not open the gate.
            return actionIdentifier == retryActionIdentifier && retryArmed ? .retry : .ignore
        case updateCategoryIdentifier:
            guard isDefaultAction else { return .ignore }
            return updateUIUp ? .bringAppForward : .showUpdate
        default:
            return .ignore
        }
    }
}

/// Whether interactive update UI is up, readable synchronously from any
/// thread.
///
/// Notification responses are delivered through the main queue, which does
/// not run further blocks while a modal alert is running inside one. A click
/// made during an alert is therefore handled only after the alert closes, so
/// `end()` clears the flag through the main queue too: behind any such click.
public final class InteractiveUIFlag: Sendable {
    private let depth = OSAllocatedUnfairLock(initialState: 0)

    public init() {}

    public var isUp: Bool { depth.withLock { $0 > 0 } }

    public func begin() {
        depth.withLock { $0 += 1 }
    }

    public func end() {
        DispatchQueue.main.async { [depth] in
            depth.withLock { $0 -= 1 }
        }
    }
}
