import Foundation

/// Pure, total mappings from the app's existing outcome and failure types to
/// the closed telemetry enums. PRIVACY: every function returns an enum only;
/// associated strings (error descriptions, messages) are never read.
///
/// The `videoEnd` functions return `nil` for a case that does not end a
/// session. Switches over our own enums have no `default:`, so a new case
/// fails to compile until it is mapped here.
public enum TelemetryMapping {
    // MARK: - Gate open

    public static func errorCategory(for outcome: OpenAttemptOutcome) -> TelemetryErrorCategory {
        switch outcome {
        case .success:
            return .none
        case .httpFailure(let status):
            return errorCategory(forHTTPStatus: status)
        case .transportFailure(let urlErrorCode):
            switch urlErrorCode {
            case URLError.Code.notConnectedToInternet.rawValue,
                 URLError.Code.networkConnectionLost.rawValue,
                 URLError.Code.dataNotAllowed.rawValue:
                return .offline
            case URLError.Code.timedOut.rawValue:
                return .timeout
            default:
                return .other
            }
        case .tokenFailure:
            return .auth
        }
    }

    /// The category of an error that ended an open, for failures no attempt
    /// record describes. Associated strings are never read.
    public static func errorCategory(forOpenError error: any Error) -> TelemetryErrorCategory {
        switch error {
        case is TokenManagerError, is KeychainError:
            return .auth
        case let error as ComelitError:
            switch error {
            case .invalidCredentials, .missingRefreshToken, .stateMismatch:
                return .auth
            case .server(let status, _):
                return errorCategory(forHTTPStatus: status)
            case .network(_, let code):
                guard let code else { return .other }
                return errorCategory(for: .transportFailure(urlErrorCode: code))
            case .decoding:
                return .other
            }
        case let error as URLError:
            return errorCategory(for: .transportFailure(urlErrorCode: error.code.rawValue))
        default:
            return .other
        }
    }

    // MARK: - Sign-in

    /// The category of an error that ended a sign-in attempt. A cancellation
    /// is not an error (`.none`). Associated strings are never read.
    public static func errorCategory(forSignInError error: any Error) -> TelemetryErrorCategory {
        if isCancellation(error) { return .none }
        switch error {
        case let error as GateClientError:
            switch error {
            case .noEndpointsFound, .noGateFound:
                return .other
            }
        default:
            return errorCategory(forOpenError: error)
        }
    }

    /// True for task cancellation, including a cancelled URLSession request
    /// (`NSURLErrorCancelled`), bare or wrapped in `ComelitError.network`.
    public static func isCancellation(_ error: any Error) -> Bool {
        switch error {
        case is CancellationError:
            return true
        case ComelitError.network(_, let code):
            return code == NSURLErrorCancelled
        case let error as URLError:
            return error.code == .cancelled
        default:
            return false
        }
    }

    /// The category of a failed request's HTTP status. Anything outside
    /// 4xx/5xx, including values that are not HTTP statuses, is `.other`.
    private static func errorCategory(forHTTPStatus status: Int) -> TelemetryErrorCategory {
        switch status {
        case 401, 403: return .auth
        case 400...499: return .http4xx
        case 500...599: return .http5xx
        default: return .other
        }
    }

    // MARK: - Door video: rtc/offer

    public static func errorCategory(for outcome: DoorVideoBusyPolicy.OfferOutcome) -> TelemetryErrorCategory {
        switch outcome {
        case .accepted: return .none
        case .doorBusy: return .doorBusy
        case .noReflexiveCandidate: return .stunTimeout
        case .unauthorized: return .auth
        case .serverError(let status): return errorCategory(forHTTPStatus: status)
        case .timedOut: return .timeout
        case .network: return .signalingFailed
        }
    }

    public static func videoEnd(for outcome: DoorVideoBusyPolicy.OfferOutcome) -> TelemetryVideoEnd? {
        switch outcome {
        case .accepted:
            return nil
        case .doorBusy, .noReflexiveCandidate, .unauthorized, .serverError, .timedOut, .network:
            return .failed
        }
    }

    public static func errorCategory(for error: DoorVideoBusyPolicy.OfferTransportError) -> TelemetryErrorCategory {
        switch error {
        case .timedOut: return .timeout
        case .other: return .signalingFailed
        }
    }

    public static func videoEnd(for error: DoorVideoBusyPolicy.OfferTransportError) -> TelemetryVideoEnd {
        switch error {
        case .timedOut, .other: return .failed
        }
    }

    // MARK: - Door video: session end

    /// `.endedByDoorOrFailure` does not say which of the two happened; callers
    /// that know more should map that instead.
    public static func errorCategory(for reason: DoorVideoSessionEndReason) -> TelemetryErrorCategory {
        switch reason {
        case .closedByClient: return .none
        case .endedByDoorOrFailure: return .other
        }
    }

    public static func videoEnd(for reason: DoorVideoSessionEndReason) -> TelemetryVideoEnd {
        switch reason {
        case .closedByClient: return .userClosed
        case .endedByDoorOrFailure: return .doorEnded
        }
    }

    public static func errorCategory(for reason: VideoDiagnosticsStage.TerminalReason) -> TelemetryErrorCategory {
        switch reason {
        case .streaming, .stopped: return .none
        case .noVideo: return .noFirstFrame
        case .failed: return .other
        }
    }

    public static func videoEnd(for reason: VideoDiagnosticsStage.TerminalReason) -> TelemetryVideoEnd? {
        switch reason {
        case .streaming: return nil
        case .noVideo, .failed: return .failed
        case .stopped: return .userClosed
        }
    }

    // MARK: - Door video: diagnostics stages

    public static func errorCategory(for outcome: VideoDiagnosticsStage.TokenOutcome) -> TelemetryErrorCategory {
        switch outcome {
        case .ok: return .none
        case .failed: return .auth
        }
    }

    public static func videoEnd(for outcome: VideoDiagnosticsStage.TokenOutcome) -> TelemetryVideoEnd? {
        switch outcome {
        case .ok: return nil
        case .failed: return .failed
        }
    }

    /// `.failure` carries only free text, so it is `.other`; prefer the
    /// `DoorVideoBusyPolicy.OfferOutcome` mapping where that value is at hand.
    public static func errorCategory(for outcome: VideoDiagnosticsStage.OfferOutcome) -> TelemetryErrorCategory {
        switch outcome {
        case .success: return .none
        case .failure: return .other
        }
    }

    public static func videoEnd(for outcome: VideoDiagnosticsStage.OfferOutcome) -> TelemetryVideoEnd? {
        switch outcome {
        case .success: return nil
        case .failure: return .failed
        }
    }

    public static func errorCategory(for code: DoorVideoNegotiationCode) -> TelemetryErrorCategory {
        switch code {
        case .noReflexiveCandidate: return .stunTimeout
        case .gatheringTimeout, .gatheringClosed: return .iceFailed
        case .microphone: return .permissionDenied
        }
    }

    public static func stunSource(for source: IceServerList.StunAddressSource) -> TelemetryStunSource {
        switch source {
        case .fresh: return .fresh
        case .cached: return .cached
        case .none: return .none
        }
    }

    /// Negotiation failures (`DoorVideoNegotiationFailure`) arrive as untyped
    /// errors with no case to switch on, so all are `.other`; use the
    /// `DoorVideoNegotiationCode` mapping where the code was captured.
    public static func errorCategory(forNegotiationError error: any Error) -> TelemetryErrorCategory {
        .other
    }

    // MARK: - Candidate pair

    public static func pairType(from remoteType: String?) -> TelemetryPairType {
        switch remoteType {
        case "relay": return .relay
        case "host": return .host
        case "srflx": return .srflx
        case "prflx": return .prflx
        default: return .unknown
        }
    }

    /// The remote type of the nominated pair, preferring one whose state is
    /// `succeeded`. `.unknown` if there is no report or no nominated pair.
    public static func pairType(from report: CandidatePairReport?) -> TelemetryPairType {
        let nominated = (report?.pairs ?? []).filter(\.nominated)
        let pair = nominated.first { $0.state == "succeeded" } ?? nominated.first
        return pairType(from: pair?.remote.type)
    }

    // MARK: - Update check

    public static func updateOutcome(for outcome: UpdateCheckOutcome) -> TelemetryUpdateOutcome {
        switch outcome {
        case .upToDate: return .upToDate
        case .updateAvailable: return .available
        case .failed: return .failed
        case .skippedBusy: return .skipped
        }
    }
}
