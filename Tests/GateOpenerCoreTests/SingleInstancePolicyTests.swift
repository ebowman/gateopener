import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `SingleInstancePolicy` (bead gateopener-cmn): the most recently
/// launched instance wins.
struct SingleInstancePolicyTests {

    private let selfPID: Int32 = 500
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func other(_ pid: Int32, secondsAfterSelf: TimeInterval) -> SingleInstancePolicy.Instance {
        SingleInstancePolicy.Instance(pid: pid, launchDate: now.addingTimeInterval(secondsAfterSelf))
    }

    private func decide(_ others: [SingleInstancePolicy.Instance]) -> SingleInstancePolicy.Decision {
        SingleInstancePolicy.decide(selfPID: selfPID, selfLaunchDate: now, others: others)
    }

    @Test func noOthersProceedsWithNothingToTerminate() {
        #expect(decide([]) == .proceed(terminate: []))
    }

    @Test func oneOlderIsTerminated() {
        #expect(decide([other(100, secondsAfterSelf: -60)]) == .proceed(terminate: [100]))
    }

    /// The older instance having a HIGHER pid must not matter: the date is
    /// compared first (pids wrap around).
    @Test func olderWithHigherPIDIsStillTerminated() {
        #expect(decide([other(900, secondsAfterSelf: -60)]) == .proceed(terminate: [900]))
    }

    @Test func severalOlderAreAllTerminatedInAscendingPIDOrder() {
        let others = [
            other(300, secondsAfterSelf: -10),
            other(100, secondsAfterSelf: -30),
            other(200, secondsAfterSelf: -20),
        ]
        #expect(decide(others) == .proceed(terminate: [100, 200, 300]))
    }

    @Test func oneNewerMakesSelfYield() {
        #expect(decide([other(100, secondsAfterSelf: 1)]) == .yield)
    }

    @Test func anyNewerAmongOlderMakesSelfYield() {
        let others = [
            other(100, secondsAfterSelf: -30),
            other(200, secondsAfterSelf: 5),
            other(300, secondsAfterSelf: -10),
        ]
        #expect(decide(others) == .yield)
    }

    @Test func equalDateLowerPIDIsTerminated() {
        #expect(decide([other(499, secondsAfterSelf: 0)]) == .proceed(terminate: [499]))
    }

    @Test func equalDateHigherPIDMakesSelfYield() {
        #expect(decide([other(501, secondsAfterSelf: 0)]) == .yield)
    }

    @Test func nilLaunchDateOtherIsTreatedAsOlder() {
        let unknown = SingleInstancePolicy.Instance(pid: 900, launchDate: nil)
        #expect(decide([unknown]) == .proceed(terminate: [900]))
    }

    @Test func selfPIDInOthersIsIgnored() {
        let others = [other(selfPID, secondsAfterSelf: 60), other(100, secondsAfterSelf: -60)]
        #expect(decide(others) == .proceed(terminate: [100]))
    }

    @Test func onlySelfPIDInOthersProceedsWithNothingToTerminate() {
        #expect(decide([other(selfPID, secondsAfterSelf: 0)]) == .proceed(terminate: []))
    }

    /// Two copies started together must not both exit, nor both survive:
    /// evaluated from each side, exactly one proceeds.
    @Test func simultaneousLaunchLeavesExactlyOneSurvivor() {
        let a = SingleInstancePolicy.Instance(pid: 10, launchDate: now)
        let b = SingleInstancePolicy.Instance(pid: 11, launchDate: now)
        let fromA = SingleInstancePolicy.decide(selfPID: a.pid, selfLaunchDate: now, others: [b])
        let fromB = SingleInstancePolicy.decide(selfPID: b.pid, selfLaunchDate: now, others: [a])
        #expect(fromA == .yield)
        #expect(fromB == .proceed(terminate: [10]))
    }
}
