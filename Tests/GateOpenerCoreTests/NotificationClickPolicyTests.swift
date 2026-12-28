import Foundation
import Testing
@testable import GateOpenerCore

struct NotificationClickPolicyTests {
    private typealias Policy = NotificationClickPolicy
    private let defaultAction = "default"

    private func action(
        _ identifier: String,
        _ category: String,
        armed: Bool = false,
        uiUp: Bool = false
    ) -> Policy.Action {
        Policy.action(
            actionIdentifier: identifier,
            isDefaultAction: identifier == defaultAction,
            categoryIdentifier: category,
            retryArmed: armed,
            updateUIUp: uiUp
        )
    }

    @Test func staleRetryAtLaunchIsIgnored() {
        #expect(action(Policy.retryActionIdentifier, Policy.failureCategoryIdentifier) == .ignore)
    }

    @Test func retryAfterArmingIsAllowed() {
        #expect(action(Policy.retryActionIdentifier, Policy.failureCategoryIdentifier, armed: true) == .retry)
    }

    @Test func updateClickBeforeArmingShowsUpdate() {
        #expect(action(defaultAction, Policy.updateCategoryIdentifier) == .showUpdate)
    }

    @Test(arguments: [false, true], [false, true])
    func updateNotificationNeverRetries(armed: Bool, uiUp: Bool) {
        for identifier in [defaultAction, Policy.retryActionIdentifier, "other"] {
            #expect(action(identifier, Policy.updateCategoryIdentifier, armed: armed, uiUp: uiUp) != .retry)
        }
    }

    @Test func updateClickWhileUpdateUIIsUpOnlyBringsAppForward() {
        #expect(action(defaultAction, Policy.updateCategoryIdentifier, uiUp: true) == .bringAppForward)
        #expect(action(defaultAction, Policy.updateCategoryIdentifier, armed: true, uiUp: true) == .bringAppForward)
    }

    @Test func unknownIdentifiersAreIgnored() {
        #expect(action("other", Policy.failureCategoryIdentifier, armed: true) == .ignore)
        #expect(action(defaultAction, Policy.failureCategoryIdentifier, armed: true) == .ignore)
        #expect(action("other", Policy.updateCategoryIdentifier, armed: true) == .ignore)
        #expect(action(Policy.retryActionIdentifier, "other", armed: true) == .ignore)
        #expect(action(defaultAction, "other", armed: true) == .ignore)
    }

    @MainActor
    @Test func flagStaysUpForWorkQueuedBeforeEnd() async {
        let flag = InteractiveUIFlag()
        #expect(!flag.isUp)

        flag.begin()
        let seen = await withCheckedContinuation { continuation in
            // Stands for a click delivered while an alert is running.
            DispatchQueue.main.async { continuation.resume(returning: flag.isUp) }
            flag.end()
        }

        #expect(seen)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(!flag.isUp)
    }
}
