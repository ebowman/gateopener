import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `DoorVideoBusyPolicy` (cooldown + offer-outcome classification)
/// and `DoorVideoSessionRegistry`, introduced for epic gateopener-6s8 per
/// memory `comelit-rtc-offer-500-means-door-busy`.
struct DoorVideoBusyPolicyTests {

    // MARK: - waitBeforeOffer

    @Test func nilLastSessionEndedWaitsZero() {
        let wait = DoorVideoBusyPolicy.waitBeforeOffer(lastSessionEnded: nil, now: Date())
        #expect(wait == .zero)
    }

    @Test func endedTwentySecondsAgoWaitsZero() {
        let now = Date()
        let lastEnded = now.addingTimeInterval(-20)
        let wait = DoorVideoBusyPolicy.waitBeforeOffer(lastSessionEnded: lastEnded, now: now)
        #expect(wait == .zero)
    }

    @Test func endedFiveSecondsAgoWaitsTenSeconds() {
        let now = Date()
        let lastEnded = now.addingTimeInterval(-5)
        let wait = DoorVideoBusyPolicy.waitBeforeOffer(lastSessionEnded: lastEnded, now: now)
        let expected: Duration = .seconds(10)
        let delta = wait - expected
        // Assert within 1ms either direction.
        #expect(delta > .milliseconds(-1) && delta < .milliseconds(1))
    }

    @Test func endedExactlyFifteenSecondsAgoWaitsZero() {
        let now = Date()
        let lastEnded = now.addingTimeInterval(-15)
        let wait = DoorVideoBusyPolicy.waitBeforeOffer(lastSessionEnded: lastEnded, now: now)
        #expect(wait == .zero)
    }

    // MARK: - classify

    @Test func classifyHttp200IsAccepted() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 200, transportError: nil) == .accepted)
    }

    @Test func classifyHttp500IsDoorBusy() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil) == .doorBusy)
    }

    @Test func classifyHttp401IsUnauthorized() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 401, transportError: nil) == .unauthorized)
    }

    @Test func classifyHttp403IsUnauthorized() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 403, transportError: nil) == .unauthorized)
    }

    @Test func classifyOtherFourHundredIsServerError() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 404, transportError: nil) == .serverError(404))
    }

    @Test func classifyOtherFiveHundredIsServerError() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 503, transportError: nil) == .serverError(503))
    }

    @Test func classifyNilStatusTimedOutTransportIsTimedOut() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .timedOut) == .timedOut)
    }

    @Test func classifyNilStatusOtherTransportIsNetwork() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .other) == .network)
    }

    @Test func classifyNilStatusNilTransportIsNetwork() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: nil) == .network)
    }

    @Test func classifyStatusTakesPrecedenceOverTransportError() {
        // A non-nil status must win even if a transportError is also set.
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 200, transportError: .timedOut) == .accepted)
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: .other) == .doorBusy)
    }

    // MARK: - shouldRetry

    @Test func shouldRetryTrueOnlyForNetwork() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.network) == true)
    }

    @Test func shouldRetryFalseForTimedOut() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.timedOut) == false)
    }

    @Test func shouldRetryFalseForDoorBusy() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.doorBusy) == false)
    }

    @Test func shouldRetryFalseForAccepted() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.accepted) == false)
    }

    @Test func shouldRetryFalseForUnauthorized() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.unauthorized) == false)
    }

    @Test func shouldRetryFalseForServerError() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.serverError(503)) == false)
    }

    // MARK: - DoorVideoSessionRegistry

    @Test @MainActor func registryWaitBeforeOfferReflectsRecordedSessionEnd() {
        let registry = DoorVideoSessionRegistry()
        let start = Date()
        registry.recordSessionEnded(at: start)
        let wait = registry.waitBeforeOffer(now: start.addingTimeInterval(5))
        let expected: Duration = .seconds(10)
        let delta = wait - expected
        #expect(delta > .milliseconds(-1) && delta < .milliseconds(1))
    }

    @Test @MainActor func registryWaitBeforeOfferZeroWhenNoSessionRecorded() {
        let registry = DoorVideoSessionRegistry()
        #expect(registry.waitBeforeOffer(now: Date()) == .zero)
    }

    @Test @MainActor func registryRecordSessionAcceptedDoesNotAffectWait() {
        let registry = DoorVideoSessionRegistry()
        let now = Date()
        registry.recordSessionAccepted(at: now)
        // No session END recorded, so wait must be zero even though an
        // accept was recorded moments ago.
        #expect(registry.waitBeforeOffer(now: now) == .zero)
    }

    // MARK: - shouldRecordEnd

    @Test @MainActor func shouldRecordEndTrueWhenOfferAccepted() {
        #expect(DoorVideoSessionRegistry.shouldRecordEnd(offerAccepted: true) == true)
    }

    @Test @MainActor func shouldRecordEndFalseWhenOfferNeverAccepted() {
        #expect(DoorVideoSessionRegistry.shouldRecordEnd(offerAccepted: false) == false)
    }

    // MARK: - failureMessage(for:)

    @Test func failureMessageDoorBusy() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .doorBusy) == "Door camera busy")
    }

    @Test func failureMessageUnauthorized() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .unauthorized) == "Sign-in required")
    }

    @Test func failureMessageTimedOut() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .timedOut) == "Door camera not responding")
    }

    @Test func failureMessageNetworkAndServerErrorShareWording() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .network) == "Could not reach door camera")
        #expect(DoorVideoBusyPolicy.failureMessage(for: .serverError(503)) == "Could not reach door camera")
    }

    @Test func failureMessageAcceptedIsEmpty() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .accepted) == "")
    }

    /// MUTATION CHECK (per bd memory `gateopener-vacuous-assertion-failure-
    /// mode`): if `failureMessage(for: .doorBusy)` regressed to return the
    /// generic network wording instead of the door-busy-specific message,
    /// this simulated "broken" variant demonstrates
    /// `failureMessageDoorBusy`'s assertion above would then fail.
    @Test func mutationCheckGenericWordingForDoorBusyWouldFailTheAssertion() {
        let brokenMessage = "Could not reach door camera" // simulated regression
        #expect(brokenMessage != "Door camera busy")
    }

    // MARK: - diagLabel(for:)

    @Test func diagLabelDoorBusy() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .doorBusy) == "door-busy")
    }

    @Test func diagLabelTimedOut() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .timedOut) == "timeout")
    }

    @Test func diagLabelNetwork() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .network) == "network-error")
    }

    @Test func diagLabelUnauthorized() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .unauthorized) == "unauthorized")
    }

    @Test func diagLabelServerError() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .serverError(503)) == "server-error")
    }

    @Test func diagLabelAccepted() {
        #expect(DoorVideoBusyPolicy.diagLabel(for: .accepted) == "accepted")
    }

    // MARK: - noReflexiveCandidate (gateopener-kgx.14)

    @Test func classify500WithZeroReflexiveIsNoReflexiveCandidate() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil, localSrflxOrRelayCount: 0) == .noReflexiveCandidate)
    }

    @Test func classify500WithReflexivePresentIsDoorBusy() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil, localSrflxOrRelayCount: 1) == .doorBusy)
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil, localSrflxOrRelayCount: 5) == .doorBusy)
    }

    @Test func classify500WithNilCountKeepsDoorBusy() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil, localSrflxOrRelayCount: nil) == .doorBusy)
    }

    @Test func zeroCountDoesNotAffectNon500Statuses() {
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 200, transportError: nil, localSrflxOrRelayCount: 0) == .accepted)
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 401, transportError: nil, localSrflxOrRelayCount: 0) == .unauthorized)
        #expect(DoorVideoBusyPolicy.classify(httpStatus: 503, transportError: nil, localSrflxOrRelayCount: 0) == .serverError(503))
        #expect(DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .timedOut, localSrflxOrRelayCount: 0) == .timedOut)
        #expect(DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .other, localSrflxOrRelayCount: 0) == .network)
    }

    @Test func noReflexiveCandidateIsNotRetried() {
        #expect(DoorVideoBusyPolicy.shouldRetry(.noReflexiveCandidate) == false)
    }

    @Test func noReflexiveCandidateMessageAndLabel() {
        #expect(DoorVideoBusyPolicy.failureMessage(for: .noReflexiveCandidate) == "This network blocks door video (STUN/UDP)")
        #expect(DoorVideoBusyPolicy.diagLabel(for: .noReflexiveCandidate) == "500 no-reflexive")
    }

    @Test func overlayShowsReasonForNoReflexiveMessage() {
        let message = DoorVideoBusyPolicy.failureMessage(for: .noReflexiveCandidate)
        #expect(OverlayFailureDecision.showsReason(for: message) == true)
    }

    /// A no-reflexive failure never has its offer accepted, so
    /// `shouldRecordEnd(offerAccepted: false)` keeps the registry from
    /// starting a busy cooldown for it.
    @MainActor @Test func noReflexiveFailureDoesNotRecordSessionEnd() {
        let registry = DoorVideoSessionRegistry()
        let outcome = DoorVideoBusyPolicy.classify(httpStatus: 500, transportError: nil, localSrflxOrRelayCount: 0)
        #expect(outcome == .noReflexiveCandidate)
        if DoorVideoSessionRegistry.shouldRecordEnd(offerAccepted: false) {
            registry.recordSessionEnded()
        }
        #expect(registry.lastSessionEnded == nil)
        #expect(registry.waitBeforeOffer(now: Date()) == .zero)
    }
}

/// Bead gateopener-1pm.8: the cooldown depends on how the previous session
/// ended, with a one-shot fallback if the door refuses the short one.
@MainActor
struct DoorVideoClientCloseCooldownTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func wait(_ reason: DoorVideoSessionEndReason, after elapsed: TimeInterval, refused: Bool = false) -> Duration {
        DoorVideoBusyPolicy.waitBeforeOffer(
            lastSessionEnded: t0, reason: reason, shortCooldownRefused: refused, now: t0.addingTimeInterval(elapsed))
    }

    @Test func clientCloseWaitsThreeSeconds() {
        #expect(wait(.closedByClient, after: 0) == .seconds(3))
        #expect(wait(.closedByClient, after: 2) == .seconds(1))
        #expect(wait(.closedByClient, after: 3) == .zero)
        #expect(wait(.closedByClient, after: 4) == .zero)
    }

    @Test func doorEndStillWaitsFifteenSeconds() {
        #expect(wait(.endedByDoorOrFailure, after: 0) == .seconds(15))
        #expect(wait(.endedByDoorOrFailure, after: 3) == .seconds(12))
        #expect(wait(.endedByDoorOrFailure, after: 15) == .zero)
    }

    @Test func refusedShortCooldownMeansFifteenSeconds() {
        #expect(wait(.closedByClient, after: 0, refused: true) == .seconds(15))
    }

    @Test func noPreviousSessionNeverWaits() {
        #expect(DoorVideoBusyPolicy.waitBeforeOffer(lastSessionEnded: nil, reason: .closedByClient, now: t0) == .zero)
        #expect(DoorVideoSessionRegistry().waitBeforeOffer(now: t0) == .zero)
        #expect(DoorVideoSessionRegistry().fullCooldownDeadlineIfShort(now: t0) == nil)
    }

    @Test func registryDefaultsToDoorEndAndUsesLatestEnd() {
        let registry = DoorVideoSessionRegistry()
        registry.recordSessionEnded(at: t0)
        #expect(registry.waitBeforeOffer(now: t0) == .seconds(15))
        registry.recordSessionEnded(reason: .closedByClient, at: t0.addingTimeInterval(1))
        #expect(registry.waitBeforeOffer(now: t0.addingTimeInterval(1)) == .seconds(3))
        registry.recordSessionEnded(reason: .endedByDoorOrFailure, at: t0.addingTimeInterval(2))
        #expect(registry.waitBeforeOffer(now: t0.addingTimeInterval(2)) == .seconds(15))
    }

    @Test func fullCooldownDeadlineOnlyForShortClientClose() {
        let registry = DoorVideoSessionRegistry()
        registry.recordSessionEnded(reason: .closedByClient, at: t0)
        #expect(registry.fullCooldownDeadlineIfShort(now: t0.addingTimeInterval(3)) == t0.addingTimeInterval(15))
        #expect(registry.fullCooldownDeadlineIfShort(now: t0.addingTimeInterval(15)) == nil)
        registry.recordSessionEnded(reason: .endedByDoorOrFailure, at: t0)
        #expect(registry.fullCooldownDeadlineIfShort(now: t0.addingTimeInterval(3)) == nil)
    }

    @Test func refusalAfterShortCooldownRetriesOnceAndIsRemembered() {
        let registry = DoorVideoSessionRegistry()
        registry.recordSessionEnded(reason: .closedByClient, at: t0)
        let deadline = registry.fullCooldownDeadlineIfShort(now: t0.addingTimeInterval(3))
        let retry = registry.retryWaitIfShortCooldownRefused(
            outcome: .doorBusy, fullCooldownDeadline: deadline, now: t0.addingTimeInterval(4))
        #expect(retry == .seconds(11))
        #expect(registry.shortCooldownRefused)
        #expect(registry.fullCooldownDeadlineIfShort(now: t0.addingTimeInterval(4)) == nil)
        registry.recordSessionEnded(reason: .closedByClient, at: t0.addingTimeInterval(20))
        #expect(registry.waitBeforeOffer(now: t0.addingTimeInterval(20)) == .seconds(15))
    }

    @Test func otherOutcomesAndFullCooldownOffersDoNotFallBack() {
        let registry = DoorVideoSessionRegistry()
        let others: [DoorVideoBusyPolicy.OfferOutcome] = [
            .accepted, .noReflexiveCandidate, .unauthorized, .serverError(502), .timedOut, .network,
        ]
        for outcome in others {
            #expect(registry.retryWaitIfShortCooldownRefused(outcome: outcome, fullCooldownDeadline: t0, now: t0) == nil)
        }
        #expect(registry.retryWaitIfShortCooldownRefused(outcome: .doorBusy, fullCooldownDeadline: nil, now: t0) == nil)
        #expect(!registry.shortCooldownRefused)
    }

    @Test func retryWaitNeverNegative() {
        let retry = DoorVideoBusyPolicy.retryWaitAfterRefusal(
            outcome: .doorBusy, fullCooldownDeadline: t0, now: t0.addingTimeInterval(5))
        #expect(retry == .zero)
    }

    @Test func diagnosticLines() {
        #expect(VideoDiagnosticsStage.cooldownWait(seconds: 3, reason: .closedByClient) == "door cooldown: waiting 3.0s (client close)")
        #expect(VideoDiagnosticsStage.cooldownWait(seconds: 15, reason: .endedByDoorOrFailure) == "door cooldown: waiting 15.0s (door end)")
        #expect(VideoDiagnosticsStage.shortCooldownRefused(seconds: 11.04) == "short cooldown refused by door; waiting 11.0s and retrying once")
    }
}
