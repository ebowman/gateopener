import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `UpdateSchedulePolicy` (bead gateopener-5r4.1).
struct UpdateSchedulePolicyTests {

    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let interval: TimeInterval = 100

    private func shouldCheck(
        secondsSinceLast: TimeInterval?,
        enabled: Bool = true,
        interval: TimeInterval? = nil
    ) -> Bool {
        UpdateSchedulePolicy.shouldCheck(
            now: now,
            lastCheck: secondsSinceLast.map { now.addingTimeInterval(-$0) },
            enabled: enabled,
            interval: interval ?? self.interval
        )
    }

    @Test func constants() {
        #expect(UpdateSchedulePolicy.defaultInterval == 86_400)
        #expect(UpdateSchedulePolicy.initialDelay == 60)
        #expect(UpdateSchedulePolicy.recheckTick == 3_600)
    }

    @Test func disabledNeverChecks() {
        #expect(!shouldCheck(secondsSinceLast: nil, enabled: false))
        #expect(!shouldCheck(secondsSinceLast: 1_000, enabled: false))
        #expect(!shouldCheck(secondsSinceLast: -1_000, enabled: false))
        #expect(!shouldCheck(secondsSinceLast: 0, enabled: false, interval: 0))
    }

    @Test(arguments: [nil, 0, 99, 100, -1] as [TimeInterval?])
    func firstEvaluationAfterLaunchIsDueWhateverTheLastCheck(secondsSinceLast: TimeInterval?) {
        let lastCheck = secondsSinceLast.map { now.addingTimeInterval(-$0) }
        #expect(UpdateSchedulePolicy.shouldCheck(
            now: now, lastCheck: lastCheck, enabled: true, interval: interval,
            isFirstEvaluationAfterLaunch: true
        ))
        #expect(!UpdateSchedulePolicy.shouldCheck(
            now: now, lastCheck: lastCheck, enabled: false, interval: interval,
            isFirstEvaluationAfterLaunch: true
        ))
    }

    @Test func laterEvaluationKeepsTheInterval() {
        #expect(!UpdateSchedulePolicy.shouldCheck(
            now: now, lastCheck: now, enabled: true, interval: interval,
            isFirstEvaluationAfterLaunch: false
        ))
    }

    @Test func neverCheckedIsDue() {
        #expect(shouldCheck(secondsSinceLast: nil))
    }

    @Test func dueAtAndAfterTheInterval() {
        #expect(shouldCheck(secondsSinceLast: 100))
        #expect(shouldCheck(secondsSinceLast: 101))
    }

    @Test func notDueBeforeTheInterval() {
        #expect(!shouldCheck(secondsSinceLast: 99))
        #expect(!shouldCheck(secondsSinceLast: 0))
    }

    @Test func lastCheckInTheFutureIsDue() {
        #expect(shouldCheck(secondsSinceLast: -1))
        #expect(shouldCheck(secondsSinceLast: -1_000_000))
    }

    @Test func nonPositiveIntervalIsAlwaysDue() {
        #expect(shouldCheck(secondsSinceLast: 0, interval: 0))
        #expect(shouldCheck(secondsSinceLast: 0, interval: -5))
        #expect(shouldCheck(secondsSinceLast: nil, interval: 0))
    }

    private func shouldNotify(_ available: String, last: String?) -> Bool {
        UpdateSchedulePolicy.shouldNotify(availableVersion: available, lastNotifiedVersion: last)
    }

    @Test func notifiesWhenNothingWasNotified() {
        #expect(shouldNotify("1.4.0", last: nil))
        #expect(shouldNotify("garbage", last: nil))
    }

    @Test func notifiesOnlyForStrictlyNewerVersion() {
        #expect(shouldNotify("1.4.1", last: "1.4.0"))
        #expect(shouldNotify("1.10", last: "1.9"))
        #expect(!shouldNotify("1.4.0", last: "1.4.0"))
        #expect(!shouldNotify("1.4", last: "1.4.0"))
        #expect(!shouldNotify("1.3.9", last: "1.4.0"))
    }

    @Test func unparseableVersionsNotifyOnlyWhenStringsDiffer() {
        #expect(shouldNotify("1.4.0-beta", last: "1.4.0"))
        #expect(shouldNotify("1.3.0", last: "garbage"))
        #expect(!shouldNotify("garbage", last: "garbage"))
    }

    @Test func automaticChecksOnlyForBundledNormalRuns() {
        #expect(UpdateSchedulePolicy.allowsAutomaticChecks(bundleIdentifier: "x", environment: [:]))
        #expect(UpdateSchedulePolicy.allowsAutomaticChecks(bundleIdentifier: "x", environment: ["GATEOPENER_MOCK": "0"]))
        #expect(!UpdateSchedulePolicy.allowsAutomaticChecks(bundleIdentifier: nil, environment: [:]))
        for mode in ["GATEOPENER_MOCK", "GATEOPENER_MOCK_SELFTEST", "GATEOPENER_VERIFY_DOOR_VIDEO"] {
            #expect(!UpdateSchedulePolicy.allowsAutomaticChecks(bundleIdentifier: "x", environment: [mode: "1"]))
        }
    }
}
