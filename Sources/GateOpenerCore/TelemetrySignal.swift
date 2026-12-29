// The complete catalogue of telemetry signals. PRIVACY: every parameter value
// is the raw value of a closed enum (bucket enums included). No free text,
// identifiers, error strings, exact durations or timestamps.

public enum TelemetryOpenSource: String, CaseIterable, Sendable {
    case appButton, widget, watch, watchComplication, shortcut, macMenu, macHotkey, notificationRetry
}

public enum TelemetryOutcome: String, CaseIterable, Sendable {
    case success, failure, cancelled
}

public enum TelemetryErrorCategory: String, CaseIterable, Sendable {
    case none, offline, timeout, auth, http4xx, http5xx, doorBusy, noFirstFrame, mediaStall
    case iceFailed, stunTimeout, signalingFailed, permissionDenied, other
}

public enum TelemetryNetwork: String, CaseIterable, Sendable {
    case wifi, cellular, wired, other, unknown
}

public enum TelemetryPairType: String, CaseIterable, Sendable {
    case relay, host, srflx, prflx, unknown
}

public enum TelemetryVideoEnd: String, CaseIterable, Sendable {
    case userClosed, hardTimeout, doorEnded, failed, superseded
}

public enum TelemetryUpdateOutcome: String, CaseIterable, Sendable {
    case upToDate, available, failed, skipped, installed, installFailed
}

/// Why a Mac video session was shown.
public enum TelemetryVideoTrigger: String, CaseIterable, Sendable {
    case gateOpen, manual
}

/// Where the STUN server address came from.
public enum TelemetryStunSource: String, CaseIterable, Sendable {
    case fresh, cached, none
}

/// A yes/no observation that may be unavailable.
public enum TelemetryFlag: String, CaseIterable, Sendable {
    case yes, no, unknown
}

public enum TelemetryMicPermission: String, CaseIterable, Sendable {
    case granted, denied, undetermined
}

public enum TelemetrySignOutReason: String, CaseIterable, Sendable {
    case user, tokenRejected
}

public enum TelemetryUpdateTrigger: String, CaseIterable, Sendable {
    case automatic, manual
}

public enum TelemetrySetting: String, CaseIterable, Sendable {
    case telemetry, launchAtLogin, automaticUpdateChecks, globalHotkey
}

public enum TelemetrySettingValue: String, CaseIterable, Sendable {
    case on, off
}

/// One telemetry signal. Can only be built by the factory functions below.
public struct TelemetrySignal: Equatable, Sendable {
    public let name: String
    public let parameters: [String: String]

    private init(_ name: String, _ parameters: [String: String]) {
        self.name = name
        self.parameters = parameters
    }

    /// One sample of every signal, built by the factories with every optional
    /// parameter present, so tests read all names and keys from the code.
    /// Add each new factory here; `docs/telemetry.md` is checked against it.
    static var catalogue: [TelemetrySignal] {
        [
            .gateOpen(source: .appButton, outcome: .success, errorCategory: .none,
                      attempts: .one, duration: .oneToTwo, network: .wifi),
            .videoSession(trigger: .manual, firstFrame: .oneToTwo, end: .userClosed, errorCategory: .none,
                          streamed: .eightToFifteen, pair: .relay, network: .wifi, attempt: .one,
                          cooldownWait: nil, stun: .fresh),
            .callSession(connect: .oneToTwo, end: .userClosed, errorCategory: .none,
                         duration: .eightToFifteen, audioIn: .yes, audioOut: .yes, video: .yes,
                         micPermission: .granted, muted: .no, pair: .relay, network: .wifi, cooldownWait: nil),
            .signIn(outcome: .success, errorCategory: .none),
            .signOut(reason: .user),
            .updateCheck(trigger: .manual, outcome: .upToDate),
            .updateInstall(outcome: .installed),
            .settingsChanged(setting: .telemetry, value: .on),
        ]
    }

    /// `GateOpener.gate.open`: one per user press.
    public static func gateOpen(
        source: TelemetryOpenSource,
        outcome: TelemetryOutcome,
        errorCategory: TelemetryErrorCategory,
        attempts: TelemetryCountBucket,
        duration: TelemetryDurationBucket,
        network: TelemetryNetwork
    ) -> TelemetrySignal {
        TelemetrySignal("GateOpener.gate.open", [
            "source": source.rawValue,
            "outcome": outcome.rawValue,
            "errorCategory": errorCategory.rawValue,
            "attempts": attempts.rawValue,
            "duration": duration.rawValue,
            "network": network.rawValue,
        ])
    }

    /// `GateOpener.video.session`: one per view-only video session.
    ///
    /// - Parameters:
    ///   - trigger: Mac only; the parameter is omitted when `nil`.
    ///   - firstFrame: `nil` (sent as `none`) if no frame ever arrived.
    ///   - streamed: `nil` (sent as `none`) if there was never any video.
    ///   - cooldownWait: `nil` (sent as `none`) if there was no door-busy wait.
    public static func videoSession(
        trigger: TelemetryVideoTrigger? = nil,
        firstFrame: TelemetryDurationBucket?,
        end: TelemetryVideoEnd,
        errorCategory: TelemetryErrorCategory,
        streamed: TelemetryDurationBucket?,
        pair: TelemetryPairType,
        network: TelemetryNetwork,
        attempt: TelemetryCountBucket,
        cooldownWait: TelemetryDurationBucket?,
        stun: TelemetryStunSource
    ) -> TelemetrySignal {
        var parameters = [
            "mode": "view",
            "firstFrame": firstFrame?.rawValue ?? "none",
            "end": end.rawValue,
            "errorCategory": errorCategory.rawValue,
            "streamed": streamed?.rawValue ?? "none",
            "pair": pair.rawValue,
            "network": network.rawValue,
            "attempt": attempt.rawValue,
            "cooldownWait": cooldownWait?.rawValue ?? "none",
            "stun": stun.rawValue,
        ]
        parameters["trigger"] = trigger?.rawValue
        return TelemetrySignal("GateOpener.video.session", parameters)
    }

    /// `GateOpener.call.session`: one per call.
    ///
    /// - Parameters:
    ///   - connect: `nil` (sent as `none`) if media never connected.
    ///   - cooldownWait: `nil` (sent as `none`) if there was no door-busy wait.
    public static func callSession(
        connect: TelemetryDurationBucket?,
        end: TelemetryVideoEnd,
        errorCategory: TelemetryErrorCategory,
        duration: TelemetryDurationBucket,
        audioIn: TelemetryFlag,
        audioOut: TelemetryFlag,
        video: TelemetryFlag,
        micPermission: TelemetryMicPermission,
        muted: TelemetryFlag,
        pair: TelemetryPairType,
        network: TelemetryNetwork,
        cooldownWait: TelemetryDurationBucket?
    ) -> TelemetrySignal {
        TelemetrySignal("GateOpener.call.session", [
            "connect": connect?.rawValue ?? "none",
            "end": end.rawValue,
            "errorCategory": errorCategory.rawValue,
            "duration": duration.rawValue,
            "audioIn": audioIn.rawValue,
            "audioOut": audioOut.rawValue,
            "video": video.rawValue,
            "micPermission": micPermission.rawValue,
            "muted": muted.rawValue,
            "pair": pair.rawValue,
            "network": network.rawValue,
            "cooldownWait": cooldownWait?.rawValue ?? "none",
        ])
    }

    /// `GateOpener.auth.signIn`.
    public static func signIn(
        outcome: TelemetryOutcome,
        errorCategory: TelemetryErrorCategory
    ) -> TelemetrySignal {
        TelemetrySignal("GateOpener.auth.signIn", [
            "outcome": outcome.rawValue,
            "errorCategory": errorCategory.rawValue,
        ])
    }

    /// `GateOpener.auth.signOut`.
    public static func signOut(reason: TelemetrySignOutReason) -> TelemetrySignal {
        TelemetrySignal("GateOpener.auth.signOut", ["reason": reason.rawValue])
    }

    /// `GateOpener.update.check` (Mac).
    public static func updateCheck(
        trigger: TelemetryUpdateTrigger,
        outcome: TelemetryUpdateOutcome
    ) -> TelemetrySignal {
        TelemetrySignal("GateOpener.update.check", [
            "trigger": trigger.rawValue,
            "outcome": outcome.rawValue,
        ])
    }

    /// `GateOpener.update.install` (Mac).
    public static func updateInstall(outcome: TelemetryUpdateOutcome) -> TelemetrySignal {
        TelemetrySignal("GateOpener.update.install", ["outcome": outcome.rawValue])
    }

    /// `GateOpener.settings.changed`.
    public static func settingsChanged(
        setting: TelemetrySetting,
        value: TelemetrySettingValue
    ) -> TelemetrySignal {
        TelemetrySignal("GateOpener.settings.changed", [
            "setting": setting.rawValue,
            "value": value.rawValue,
        ])
    }
}
