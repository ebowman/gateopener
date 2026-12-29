import Foundation
import Testing
@testable import GateOpenerCore

struct TelemetryMappingTests {
    typealias M = TelemetryMapping

    private static let httpStatuses: [(Int, TelemetryErrorCategory)] = [
        (-1, .other), (0, .other), (99, .other), (100, .other), (302, .other), (399, .other),
        (400, .http4xx), (401, .auth), (403, .auth), (404, .http4xx), (429, .http4xx),
        (499, .http4xx), (500, .http5xx), (503, .http5xx), (599, .http5xx), (600, .other),
    ]

    @Test func openAttemptOutcomes() {
        var table: [(OpenAttemptOutcome, TelemetryErrorCategory)] = [
            (.success(status: 202), .none),
            (.success(status: 200), .none),
            (.transportFailure(urlErrorCode: NSURLErrorNotConnectedToInternet), .offline),
            (.transportFailure(urlErrorCode: NSURLErrorNetworkConnectionLost), .offline),
            (.transportFailure(urlErrorCode: NSURLErrorDataNotAllowed), .offline),
            (.transportFailure(urlErrorCode: NSURLErrorTimedOut), .timeout),
            (.transportFailure(urlErrorCode: NSURLErrorCannotFindHost), .other),
            (.transportFailure(urlErrorCode: -1), .other),
            (.tokenFailure(description: "secret"), .auth),
        ]
        table += Self.httpStatuses.map { (.httpFailure(status: $0.0), $0.1) }
        for (outcome, expected) in table {
            #expect(M.errorCategory(for: outcome) == expected, "\(outcome)")
        }
    }

    @Test func offerOutcomes() {
        var table: [(DoorVideoBusyPolicy.OfferOutcome, TelemetryErrorCategory, TelemetryVideoEnd?)] = [
            (.accepted, .none, nil),
            (.doorBusy, .doorBusy, .failed),
            (.noReflexiveCandidate, .stunTimeout, .failed),
            (.unauthorized, .auth, .failed),
            (.timedOut, .timeout, .failed),
            (.network, .signalingFailed, .failed),
        ]
        table += Self.httpStatuses.map { (.serverError($0.0), $0.1, .failed) }
        for (outcome, category, end) in table {
            #expect(M.errorCategory(for: outcome) == category, "\(outcome)")
            #expect(M.videoEnd(for: outcome) == end, "\(outcome)")
        }
    }

    @Test func offerTransportErrors() {
        let table: [(DoorVideoBusyPolicy.OfferTransportError, TelemetryErrorCategory)] = [
            (.timedOut, .timeout), (.other, .signalingFailed),
        ]
        for (error, category) in table {
            #expect(M.errorCategory(for: error) == category)
            #expect(M.videoEnd(for: error) == .failed)
        }
    }

    @Test func sessionEndReasons() {
        #expect(M.errorCategory(for: DoorVideoSessionEndReason.closedByClient) == .none)
        #expect(M.videoEnd(for: DoorVideoSessionEndReason.closedByClient) == .userClosed)
        #expect(M.errorCategory(for: DoorVideoSessionEndReason.endedByDoorOrFailure) == .other)
        #expect(M.videoEnd(for: DoorVideoSessionEndReason.endedByDoorOrFailure) == .doorEnded)
    }

    @Test func terminalReasons() {
        let table: [(VideoDiagnosticsStage.TerminalReason, TelemetryErrorCategory, TelemetryVideoEnd?)] = [
            (.streaming(afterSeconds: 1.5), .none, nil),
            (.noVideo, .noFirstFrame, .failed),
            (.failed(message: "secret"), .other, .failed),
            (.stopped, .none, .userClosed),
        ]
        for (reason, category, end) in table {
            #expect(M.errorCategory(for: reason) == category, "\(reason)")
            #expect(M.videoEnd(for: reason) == end, "\(reason)")
        }
    }

    @Test func diagnosticsTokenAndOfferOutcomes() {
        #expect(M.errorCategory(for: VideoDiagnosticsStage.TokenOutcome.ok) == .none)
        #expect(M.videoEnd(for: VideoDiagnosticsStage.TokenOutcome.ok) == nil)
        #expect(M.errorCategory(for: VideoDiagnosticsStage.TokenOutcome.failed("secret")) == .auth)
        #expect(M.videoEnd(for: VideoDiagnosticsStage.TokenOutcome.failed("secret")) == .failed)

        #expect(M.errorCategory(for: VideoDiagnosticsStage.OfferOutcome.success) == .none)
        #expect(M.videoEnd(for: VideoDiagnosticsStage.OfferOutcome.success) == nil)
        #expect(M.errorCategory(for: VideoDiagnosticsStage.OfferOutcome.failure("500")) == .other)
        #expect(M.videoEnd(for: VideoDiagnosticsStage.OfferOutcome.failure("500")) == .failed)
    }

    @Test func negotiationErrorsAreOther() {
        let error = NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "ice-no-reflexive"])
        #expect(M.errorCategory(forNegotiationError: error) == .other)
    }

    @Test func pairTypeStrings() {
        let table: [(String?, TelemetryPairType)] = [
            ("relay", .relay), ("host", .host), ("srflx", .srflx), ("prflx", .prflx),
            (nil, .unknown), ("", .unknown), ("RELAY", .unknown), ("192.0.2.1", .unknown),
        ]
        for (type, expected) in table {
            #expect(M.pairType(from: type) == expected, "\(type ?? "nil")")
        }
    }

    @Test func pairTypeFromReport() {
        func pair(_ remote: String, state: String = "succeeded", nominated: Bool = true) -> CandidatePairReport.Pair {
            let local = CandidatePairReport.Candidate(type: "host", protocol: "udp", family: "ipv4")
            let other = CandidatePairReport.Candidate(type: remote, protocol: "udp", family: "ipv4")
            return .init(state: state, nominated: nominated, local: local, remote: other,
                         requestsSent: 1, responsesReceived: 1)
        }
        let table: [(CandidatePairReport?, TelemetryPairType)] = [
            (nil, .unknown),
            (CandidatePairReport(), .unknown),
            (CandidatePairReport(pairs: []), .unknown),
            (CandidatePairReport(error: "x"), .unknown),
            (CandidatePairReport(pairs: [pair("relay", nominated: false)]), .unknown),
            (CandidatePairReport(pairs: [pair("host", state: "failed"), pair("relay")]), .relay),
            (CandidatePairReport(pairs: [pair("srflx", state: "in-progress")]), .srflx),
            (CandidatePairReport(pairs: [pair("bogus")]), .unknown),
        ]
        for (report, expected) in table {
            #expect(M.pairType(from: report) == expected, "\(String(describing: report))")
        }
    }

    @Test func updateOutcomes() {
        let manifest = UpdateManifest(latestVersion: "1.0.0", notes: "", dmgURL: "", dmgSHA256: "")
        let table: [(UpdateCheckOutcome, TelemetryUpdateOutcome)] = [
            (.upToDate, .upToDate),
            (.updateAvailable(manifest), .available),
            (.failed("secret"), .failed),
            (.skippedBusy, .skipped),
        ]
        for (outcome, expected) in table {
            #expect(M.updateOutcome(for: outcome) == expected)
        }
    }
}

struct SignInErrorMappingTests {
    @Test(arguments: [
        (ComelitError.invalidCredentials, TelemetryErrorCategory.auth),
        (.missingRefreshToken, .auth),
        (.stateMismatch, .auth),
        (.server(status: 401, body: "x"), .auth),
        (.server(status: 429, body: "x"), .http4xx),
        (.server(status: 503, body: "x"), .http5xx),
        (.network("x", code: URLError.Code.notConnectedToInternet.rawValue), .offline),
        (.network("x", code: URLError.Code.timedOut.rawValue), .timeout),
        (.network("x"), .other),
        (.decoding("x"), .other),
    ])
    func comelitErrors(error: ComelitError, expected: TelemetryErrorCategory) {
        #expect(TelemetryMapping.errorCategory(forSignInError: error) == expected)
    }

    @Test func otherErrorTypes() {
        let map = { TelemetryMapping.errorCategory(forSignInError: $0) }
        #expect(map(URLError(.notConnectedToInternet)) == .offline)
        #expect(map(URLError(.timedOut)) == .timeout)
        #expect(map(URLError(.badURL)) == .other)
        #expect(map(TokenManagerError.notConfigured) == .auth)
        #expect(map(KeychainError.decodeFailed) == .auth)
        #expect(map(GateClientError.noGateFound) == .other)
        #expect(map(GateClientError.noEndpointsFound) == .other)
        #expect(map(CancellationError()) == .none)
        struct Unknown: Error {}
        #expect(map(Unknown()) == .other)
    }
}
