import AVFoundation
import Foundation
import GateOpenerCore
import Network
import WebKit
import os

/// The full state of an iOS `DoorVideoSession`, as far as the UI needs to
/// know. Named `State` (nested, not `DoorVideoSessionState`) since this type
/// is not exposed outside `DoorVideoSession` and the app target has no
/// competing top-level type of that name — contrast the macOS
/// `Sources/GateOpener/DoorVideoSession.swift`, which is a free enum.
extension DoorVideoSession {
    public enum State: Equatable, Sendable {
        /// Nothing has happened yet; `start()` has not been called.
        case idle
        /// `start()` is in flight: resolving a token, discovering the
        /// camera endpoint, negotiating, and waiting for the `rtc/offer`
        /// round trip.
        case connecting
        /// The peer connection is up and the door is sending live frames
        /// (per the "frame" message-handler liveness channel, NOT ICE
        /// state — see this type's doc comment).
        case streaming
        /// The session ended normally: `stop()` was called, the door's
        /// ~28-30s streaming window elapsed, or the liveness detector
        /// declared a stall.
        case ended
        /// The session could not be established, or ended abnormally.
        /// `String` is a SHORT, human-readable message safe to show
        /// directly in UI — never a raw error dump.
        case failed(String)
    }
}

extension DoorVideoSession.State {
    /// Maps this app-layer state down to `GateOpenerCore`'s payload-free
    /// `DoorVideoSessionPhase`, mirroring the macOS
    /// `DoorVideoSessionState.phase` mapping (see that file's doc comment).
    /// Deliberately exhaustive with NO `default` clause.
    var phase: DoorVideoSessionPhase {
        switch self {
        case .idle: return .idle
        case .connecting: return .connecting
        case .streaming: return .streaming
        case .ended: return .ended
        case .failed: return .failed
        }
    }
}

/// Bead gateopener-1pm.4: which kind of session `start(mode:)` should
/// establish.
extension DoorVideoSession {
    public enum Mode: Equatable, Sendable {
        /// The only mode that existed before this bead. Recvonly audio,
        /// muted `<video>`, no mic prompt, no recording indicator. EVERY
        /// existing call site (`start()`, no argument) gets this — this
        /// bead changes NOTHING about their behavior.
        case view
        /// Bead gateopener-1pm.1/1pm.3's spike + `door-video.html` work,
        /// wired to a UI by bead 1pm.5: acquires the phone's microphone
        /// before negotiating, offers audio sendrecv, plays the door's
        /// audio through a separate `<audio>` element, and runs the phone's
        /// `AVAudioSession` in `.playAndRecord`/`.voiceChat` for the
        /// session's duration — see `audioSessionPlan(for:)` below.
        case call
    }
}

/// Establishes and owns exactly ONE live WebRTC session against the Comelit
/// door camera on iOS, driven by WKWebView's own WebRTC stack (NOT
/// libwebrtc — see bd memory `gateopener-yjn-spike-result-wkwebview-webkit-
/// s-own`: WebKit's independent implementation receives real RTP from the
/// door station).
///
/// Unlike the macOS counterpart (`Sources/GateOpener/DoorVideoSession.swift`,
/// which polls a hidden `<canvas>` for JPEG frames because its host window
/// is a never-key `NSPanel`), the iOS window IS key, so the page's `<video>`
/// element is displayed DIRECTLY inside `webView` — no canvas capture, no
/// frame-polling loop. Liveness is instead driven by a `WKScriptMessageHandler`
/// channel ("frame") that the page's own `requestVideoFrameCallback` loop
/// posts to at ~2Hz (see `Resources/door-video.html`).
///
/// ## The recipe (load-bearing, proven against real hardware — do not
/// improvise any element of this; see bd memories
/// `gateopener-live-video-architecture`, `gateopener-yjn-spike-result-
/// wkwebview-webkit-s-own`)
///
///  - `Resources/door-video.html` builds recvonly audio+video transceivers,
///    AUDIO ADDED BEFORE VIDEO, plus a `createDataChannel('data')`.
///  - Non-trickle ICE: the page waits for `iceGatheringState === 'complete'`
///    before returning the offer SDP.
///  - Comelit's STUN host is pre-resolved to IPs via
///    `GateOpenerCore.IceServerList` (shared with macOS, bead
///    gateopener-6s8.5) and injected as `window.__ICE_SERVERS__` before
///    the page negotiates.
///  - The `rtc/offer` PUT is issued from Swift via `URLSession`, using a
///    token obtained through `GateOpenerCore`'s `TokenManager`. THE BEARER
///    TOKEN NEVER REACHES PAGE JS — only the offer/answer SDP strings cross
///    the Swift/JS boundary.
///  - `'#'` in the endpoint id is replaced with `%23` only before building
///    the `rtc/offer` URL.
///  - NEVER use ICE connection state to end a session: ICE stays
///    "connected" for ~10s after the door actually stops sending media
///    (measured on macOS against the same hardware/protocol).
///
/// ## GOTCHA
///
/// Plain `evaluateJavaScript(_:)` fails with `WKErrorDomain` code 5
/// ("unsupported type") on ANY Promise-returning expression. Every async
/// call into the page uses `callAsyncJavaScript(_:contentWorld:)` with an
/// explicit `return await ...;` body instead.
@MainActor
public final class DoorVideoSession: NSObject {
    private static let logger = Logger(subsystem: "ie.boboco.GateOpener", category: "video")

    /// The friendly-name substring (case-insensitive) used to pick the door
    /// camera endpoint out of discovery results.
    private static let cameraFriendlyNameHint = "entry"

    /// The known door-camera endpoint id suffix, used as a fallback when no
    /// endpoint's `friendlyName` matches `cameraFriendlyNameHint`.
    private static let cameraEndpointIdSuffix = "VIP#EN#SB100001"

    private static let stunHost = "stun.cloud.comelitgroup.com"
    private static let stunPort = 3478

    /// Upper bound on the STUN host DNS lookup (bead gateopener-nq7: a
    /// blocking `getaddrinfo` on the main actor stalled on cellular and the
    /// iOS watchdog killed the app, 0x8BADF00D). Healthy resolution takes
    /// tens of ms; 2s sits under the 3s STUN fail-fast (gateopener-kgx.14)
    /// and the page's 15s ICE-gather cap. On timeout resolution is treated
    /// as failed (`[]`) and the hostname-form STUN entry is still injected.
    private static let stunResolveTimeout: TimeInterval = 2

    /// Per-attempt bound on the `rtc/offer` PUT, matching macOS's
    /// `DoorVideoSession.putOfferOnce` exactly. `internal` (not `private`)
    /// so `@testable import GateOpener` test targets can assert the built
    /// request carries this value without exercising a real `URLSession`
    /// round trip.
    ///
    /// Set explicitly on the REQUEST (not relying on the session's
    /// configuration): `URLRequest.timeoutInterval` takes precedence over
    /// `URLSessionConfiguration.timeoutIntervalForRequest` for the request
    /// it is set on, per Foundation's documented behavior, so this is
    /// effective regardless of the session's configuration UNLESS that
    /// configuration's `timeoutIntervalForRequest` is somehow shorter than
    /// this and takes priority in some undocumented edge case -- the real
    /// call sites use `URLSession.shared`, whose default configuration's
    /// `timeoutIntervalForRequest` is 60s (longer than this), so this
    /// request-level timeout is the binding one in practice.
    static let offerTimeout: TimeInterval = 12

    /// Hard ceiling on total session length, matching the door's own
    /// ~28-30s streaming window plus slack — measured on macOS against the
    /// same hardware/protocol (bd memory `gateopener-live-video-
    /// architecture`). This is a BACKSTOP only; the liveness detector
    /// (stall on no new frame) is expected to fire first in the normal
    /// case where the door cuts the stream on schedule.
    private static let hardTimeout: TimeInterval = 35

    /// How long with no new "frame" message before the session is declared
    /// stalled and ended. Matches the plateau-detection intent of
    /// `GateOpenerCore.DoorVideoLiveness` (macOS drives the same decision
    /// off RTP counter progress instead, since it has no direct per-frame
    /// callback channel into a displayed `<video>` element).
    private static let plateauInterval: TimeInterval = 6

    /// How long after `sessionStartedAt` with NO frame ever having arrived
    /// before the session is declared failed (as opposed to a stall, which
    /// only applies once at least one frame has been seen — see
    /// `livenessVerdict(elapsedSinceStart:sinceLastFrame:hardTimeout:plateau:
    /// firstFrameTimeout:)`). This is the "rtc/offer succeeded (HTTP 200 +
    /// answer applied) but the door never actually sends media" case from
    /// bead gateopener-12h.10 (2 of 5 rapid reopens got 200 but zero
    /// frames). Matches `../comelit`'s `FIRST_FRAME_TIMEOUT_SECONDS`.
    ///
    /// Instance-level (not `static`) so it is injectable per-session for
    /// tests, but every real call site relies on the default.
    private let firstFrameTimeout: TimeInterval

    /// The `WKWebView` hosting `door-video.html`. Exposed directly (rather
    /// than wrapped in a custom view) because the `<video>` element inside
    /// the page is displayed DIRECTLY on iOS — see this type's doc comment
    /// for why that differs from the macOS canvas-capture approach.
    public let webView: WKWebView

    /// Current state; mutating this always invokes `onStateChange`.
    public private(set) var state: State = .idle {
        didSet {
            guard oldValue != state else { return }
            diagnostics.append("[\(Self.diagTimestamp())] state: \(oldValue) -> \(state)")
            switch state {
            case .ended, .failed:
                // Bead gateopener-1pm.4: for a `.call` session, log "hang up
                // (user)"/"hang up (ended)" at this SAME choke point, BEFORE
                // persisting, so the line is captured in the persisted log
                // below — `terminatedByUser` is set only by `stop()`, so
                // every other terminal transition (liveness watchdog,
                // negotiation/offer/answer failure, mic preflight) logs
                // "ended". A no-op for `.view` (unchanged from before this
                // bead).
                //
                // FIX (reviewer-flagged gap): also gated on
                // `didActivateCallAudio` — a `.call` session that fails
                // BEFORE `activateCallAudioSession()` ever ran (denied mic
                // preflight, "No camera"/"Sign-in required", an
                // `injectIceServers` failure, `stop()` before activation)
                // never activated any audio session, so it has nothing to
                // "hang up" from. This is checked here (before the flag is
                // cleared by `restoreAmbientAudioSessionIfNeeded()` below,
                // in the same `didSet` invocation) rather than inside that
                // method, so the line still lands BEFORE `persistDiagnostics
                // ()` as documented above. A SECOND terminal transition on
                // the same attempt (e.g. `stop()` racing `startNegotiation()`
                // and then a pending-await failure both firing `state =`)
                // sees the flag already cleared by the first transition's
                // restore, so it does not log "hang up" twice either.
                if mode == .call, didActivateCallAudio {
                    diagnostics.append("[\(Self.diagTimestamp())] hang up (\(terminatedByUser ? "user" : "ended"))")
                }

                // Covers early-return failure paths inside `start()` that
                // set `state` directly rather than going through
                // `stop()`/`endDueToLiveness(reason:)` (e.g. "No camera",
                // "Sign-in required") -- those two call sites ALSO persist,
                // redundantly but harmlessly, so every terminal transition
                // is guaranteed to leave a persisted log regardless of
                // which code path produced it.
                persistDiagnostics()

                // Registry bookkeeping lives at this SAME choke point (bead
                // gateopener-41m.9), for the identical reason: EVERY terminal
                // transition — `stop()`, `endDueToLiveness(reason:)`,
                // `endDueToNoFirstFrame()` (the first-frame-timeout path from
                // gateopener-41m.8, which ends via `performLivenessTeardown`
                // AFTER the offer was accepted), and every early-return
                // `.failed` inside `start()` — passes through here exactly
                // once (this `didSet` already only fires on a genuine value
                // change). See `DoorVideoSessionRegistry.
                // shouldRecordEnd(offerAccepted:)`'s doc comment for why a
                // session that never had its offer accepted must NOT record
                // an end.
                if DoorVideoSessionRegistry.shouldRecordEnd(offerAccepted: offerAccepted) {
                    registry.recordSessionEnded(reason: endReason)
                }

                // Bead gateopener-1pm.4: restores a `.call` session's
                // AVAudioSession to `.ambient`/inactive at this SAME choke
                // point — see that method's doc comment for why living here
                // guarantees "exactly once, on every terminal transition"
                // for free. A no-op for `.view` (that mode's audio session
                // is never touched by anything but the one-time `.ambient`
                // apply on a SUCCESSFUL connection, in `start()`).
                restoreAmbientAudioSessionIfNeeded()
            case .streaming:
                // Bead gateopener-672.30: iOS pauses/refuses inline media
                // playback in a hidden (opacity-0) web view, and by the
                // time this session reaches `.streaming` (the first "frame"
                // message has already arrived — see `recordFrameReceived`),
                // WebKit may have paused the element regardless. Re-issue
                // play() defensively on every transition into `.streaming`
                // — `ensurePlaying()` itself is a no-op ("playing") when
                // the element is already playing.
                callEnsurePlaying()
            case .idle, .connecting:
                break
            }
            onStateChange?(state)
        }
    }

    /// Invoked on every state transition. Always invoked on the main actor.
    public var onStateChange: ((State) -> Void)?

    /// Release-build diagnostics for THIS session attempt (bead
    /// gateopener-672.27) -- see `VideoDiagnostics`'s doc comment. Exposed
    /// so callers (or tests) can inspect the in-flight log, though the
    /// canonical read path for the UI is `VideoDiagnostics.loadLast(from:)`
    /// against the persisted app-group defaults, not this live instance.
    public let diagnostics = VideoDiagnostics()

    private let tokenManager: TokenManager
    private let gateClient: any GateOpening
    private let appSettings: AppSettings
    private let urlSession: URLSession

    /// The `DoorVideoSessionRegistry` consulted for the door-busy cooldown
    /// (bead gateopener-41m.9), mirroring macOS's `DoorVideoSession`, which
    /// always uses `DoorVideoSessionRegistry.shared`. Injectable (default
    /// `.shared`) purely so tests can supply an isolated instance rather
    /// than mutating the process-wide singleton.
    private let registry: DoorVideoSessionRegistry

    /// Sleeps out the door-busy cooldown computed from `registry`. Injected
    /// (default `Task.sleep(for:)`) so tests can observe/skip the actual
    /// wait without a real delay.
    private let cooldownSleep: (Duration) async throws -> Void

    /// Guards `stop()` idempotency and lets `start()`'s in-flight guards
    /// (`guard !hasStopped else { return }`) bail out promptly if `stop()`
    /// races an in-progress `start()`. `start()` itself is re-entrant per
    /// `GateOpenerCore.DoorVideoSessionRetention` — see that method's doc
    /// comment — rather than guarded by a separate "already started" flag.
    private var hasStopped = false

    /// Per-attempt generation token (bead gateopener-jse). `start(mode:)`
    /// increments it at the same synchronous point it resets `hasStopped`,
    /// captures the new value in a local (`attempt`), and checks `isCurrent(_:)` after
    /// EVERY `await`. `hasStopped` alone cannot tell "stopped" from "stopped
    /// and then restarted": stop() -> start() flips it back to `false`, so an
    /// earlier invocation still suspended at an `await` would pass its guard
    /// and race the new attempt. `stop()` deliberately does NOT bump it:
    /// `hasStopped` stays `true` from `stop()` until the next `start()`,
    /// which bumps and un-sets it in one non-suspending region, so an old
    /// invocation can never observe "not stopped AND same generation".
    private var generation: UInt64 = 0

    /// `true` iff the attempt that captured `token` is still the live one:
    /// not stopped, and no newer `start()` has begun.
    private func isCurrent(_ token: UInt64) -> Bool {
        !hasStopped && token == generation
    }

    /// `true` iff a newer `start()` has begun since `token` was captured.
    /// Used at `catch` sites, where the pre-existing behaviour on a plain
    /// `stop()` (no restart) is deliberately unchanged; only a SUPERSEDED
    /// attempt must go inert.
    private func isSuperseded(_ token: UInt64) -> Bool {
        token != generation
    }

    /// `true` once `door-video.html` has finished loading for the current
    /// attempt, i.e. the page may own an `RTCPeerConnection` that `stop()`
    /// must close before blanking it.
    private var pageLoaded = false

    /// Longest `stop()` waits for the page's close before blanking anyway.
    private static let pageCloseTimeout: Duration = .milliseconds(500)

    /// The close `stop()` runs in the page: `teardownJS` plus
    /// `markClosing()`, as one plain (non-async-function) script.
    private static let pageCloseJS = """
        if (window.markClosing) { window.markClosing(); }
        if (window.hangUp) { window.hangUp(); } else if (window.closeSession) { window.closeSession(); }
        null;
        """

    /// Set to `true` the instant an `rtc/offer` PUT is accepted (HTTP 200)
    /// by the door. Consulted at every terminal transition (`.ended`,
    /// `.failed`, `stop()`) via `DoorVideoSessionRegistry.
    /// shouldRecordEnd(offerAccepted:)` to decide whether that transition
    /// should call `registry.recordSessionEnded()` — a session that never
    /// occupied the door's one session slot must NOT start a busy-cooldown
    /// window for the NEXT attempt. Mirrors macOS's `DoorVideoSession.
    /// offerAccepted` exactly.
    private var offerAccepted = false

    /// Bead gateopener-1pm.8: how this attempt ended, as reported to
    /// `registry`. Only `stop()` on a not-yet-ended/failed session changes it
    /// to `.closedByClient`; every other path leaves the conservative default.
    private var endReason: DoorVideoSessionEndReason = .endedByDoorOrFailure

    /// Bead gateopener-1pm.4: which mode THIS session attempt is running as
    /// — `.view` (the default) or `.call`. Set at the top of `start(mode:)`
    /// (after the `#if DEBUG` stub early-return, so a `debugStub(mode:)`
    /// session's pre-set value is never clobbered by whatever argument a
    /// caller happens to pass to `start()` — see `debugStub`'s doc comment)
    /// and read by every call-mode-specific decision in this file: the
    /// `state.didSet` terminal-transition choke point (hang-up diagnostics,
    /// `restoreAmbientAudioSessionIfNeeded()`), `hangUpPageIfNeeded()`, and
    /// `activateCallAudioSession()`.
    private var mode: Mode = .view

    /// Bead gateopener-1pm.4: `true` only when `stop()` itself is the cause
    /// of the CURRENT terminal transition (as opposed to the liveness
    /// watchdog, a negotiation/offer/answer failure, or any other
    /// early-return `.failed(...)` inside `start()`) — consulted by the
    /// `state.didSet` choke point to log "hang up (user)" vs. "hang up
    /// (ended)" for a `.call` session. Reset to `false` at the top of
    /// `start(mode:)`'s per-session reset, mirroring `hasStopped`.
    private var terminatedByUser = false

    /// Bead gateopener-1pm.4 FIX (reviewer-flagged gap): `true` only after
    /// `activateCallAudioSession()` has actually attempted to activate a
    /// `.call` session's `AVAudioSession` — set `true` at the end of that
    /// method, regardless of whether the underlying `apply`/`setActive`
    /// calls threw (both are `try?`). `restoreAmbientAudioSessionIfNeeded()`
    /// consults (and clears) this flag so it only undoes an activation that
    /// actually happened, and only ONCE: a `.call` session that fails BEFORE
    /// `activateCallAudioSession()` runs (denied mic preflight, "No
    /// camera"/"Sign-in required", an `injectIceServers` failure, or
    /// `stop()` landing before `start()` reaches that call) never sets this
    /// `true`, so its single terminal transition is a correct no-op instead
    /// of an unbalanced `.ambient`/`setActive(false)` pair. And because
    /// `restoreAmbientAudioSessionIfNeeded()` clears the flag back to
    /// `false` after doing its work, a SECOND terminal transition on the
    /// same attempt (e.g. `stop()` landing mid-`startNegotiation()`, whose
    /// pending `await` then throws into the `.failed(...)` catch — a second
    /// `state.didSet` firing after the first already restored) is also a
    /// no-op, guaranteeing the restore (and the "hang up (…)" diagnostics
    /// line, gated on this same flag at its call site) runs AT MOST once
    /// per activation. Reset to `false` at the top of `start(mode:)`'s
    /// per-session reset, mirroring `hasStopped`/`terminatedByUser` —
    /// defensive, since every terminal transition already clears it, but
    /// keeps a reused instance's invariant explicit.
    private var didActivateCallAudio = false

    /// Bead gateopener-1pm.4: performs the actual `AVAudioSession`
    /// category/active-state changes `activateCallAudioSession()`/
    /// `restoreAmbientAudioSessionIfNeeded()` below decide on, behind a
    /// seam (`AudioSessionControlling`) so a DEBUG-only test double can
    /// prove those decisions fire on the right transitions WITHOUT ever
    /// touching the process's real audio session — a `.call` debug stub
    /// driven from a test target must never actually activate
    /// `.playAndRecord` on whatever machine/simulator is running the test
    /// suite. Defaults to the real `AVAudioSession.sharedInstance()`
    /// wrapper for every production call site; `debugStub` below overrides
    /// this default to a no-op fake, the same divergence-from-production-
    /// default pattern already used for `registry` there (see that
    /// factory's doc comment).
    private let audioSessionController: AudioSessionControlling

    /// Non-`nil` while `start()` is sleeping out a door-busy cooldown before
    /// issuing the `rtc/offer` PUT (bead gateopener-41m.9); the deadline the
    /// wait is sleeping until. `nil` at every other time (before the wait
    /// starts, after it ends, and on every terminal transition). Surfaced to
    /// `DoorVideoCoordinator` via `onCooldownChange`.
    private(set) var cooldownUntil: Date? {
        didSet {
            guard oldValue != cooldownUntil else { return }
            onCooldownChange?(cooldownUntil)
        }
    }

    /// Invoked on every `cooldownUntil` change. Always invoked on the main
    /// actor, mirroring `onStateChange`.
    public var onCooldownChange: ((Date?) -> Void)?

    private var pageLoadContinuation: CheckedContinuation<Void, Never>?

    /// Timestamp (wall-clock) of the most recent "frame" message received
    /// from the page, or the session start time if none has arrived yet.
    /// Used by the liveness watchdog to detect a stall.
    private var lastFrameAt: Date?

    /// Wall-clock time `start()` began negotiating, used for the hard
    /// timeout.
    private var sessionStartedAt: Date?

    /// Polls for liveness (new "frame" messages) and enforces the hard
    /// timeout; cancelled by `stop()`.
    private var livenessTask: Task<Void, Never>?

    #if DEBUG
    /// Set only by `debugStub(connectingDelay:streamingDuration:failAfter:
    /// failBeforeActivation:)` below. When non-`nil`, `start()` skips ALL
    /// real work (no network, no WKWebView page load, no token resolution)
    /// and instead runs this canned timeline — see that factory's doc
    /// comment. `failAfter == nil` runs the normal `.connecting` ->
    /// `.streaming` -> `.ended` timeline; `failAfter == message` instead
    /// finishes as `.failed(message)` after `connectingDelay` (never
    /// reaching `.streaming`).
    ///
    /// `failBeforeActivation` (bead gateopener-1pm.4 FIX, reviewer-flagged
    /// gap): when non-`nil`, mimics a `.call` session that fails BEFORE
    /// `activateCallAudioSession()` ever runs (e.g. the real `start(mode:)`
    /// denied-mic-preflight path) — `.idle` transitions straight to
    /// `.failed(failBeforeActivation)`, never through `.connecting`, and
    /// `activateCallAudioSession()` is never called. Takes priority over
    /// `failAfter` if both are somehow set (they never are in practice —
    /// `debugStub` only ever sets one).
    private var debugStubTimeline: (
        connectingDelay: TimeInterval,
        streamingDuration: TimeInterval,
        failAfter: String?,
        failBeforeActivation: String?
    )?
    #endif

    /// Builds the `WKWebViewConfiguration` used to load `door-video.html`.
    /// Factored out (bead gateopener-1pm.1) so `MicProbe`'s standalone,
    /// session-free web view (built by the DEBUG-only `--mic-probe` launch
    /// flag / Settings' "Run mic probe" row) is GUARANTEED to run under the
    /// exact same inline-playback/autoplay/PiP configuration a real session
    /// does, rather than a hand-copied duplicate liable to drift out of
    /// sync. Deliberately does NOT attach a `WKUserContentController`'s
    /// message handlers ("frame"/"diag") — those forward to a
    /// `DoorVideoSession` instance (see `init`'s weak-forwarder rationale
    /// below) and are irrelevant to `MicProbe`, which reads its result
    /// directly from `callAsyncJavaScript`'s return value.
    static func makeWebViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // Without these two, iOS refuses to autoplay the <video> element
        // inline and the view stays permanently black: WKWebView defaults
        // to requiring an explicit user gesture before ANY media plays, and
        // to allowing playback only fullscreen unless inline playback is
        // explicitly opted into.
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // The stream is recvonly/muted (v1 has no door audio) and shown
        // inline in the app's own UI; Picture in Picture would only ever
        // be a confusing, unwanted affordance here.
        config.allowsPictureInPictureMediaPlayback = false
        return config
    }

    /// - Parameter appSettings: Supplies `cachedGates` — the last
    ///   locally-persisted discovery result (`GateController.discover()`
    ///   writes it; see that type and `AppSettings.cachedGates`'s doc
    ///   comments) — so `resolveCameraEndpointId()` can answer "is there a
    ///   camera?" without a network call when a camera was already found by
    ///   a previous discovery. See that method's doc comment for the full
    ///   cache-then-live-discovery policy.
    public init(
        tokenManager: TokenManager,
        gateClient: any GateOpening,
        appSettings: AppSettings,
        urlSession: URLSession = .shared,
        firstFrameTimeout: TimeInterval = 10,
        registry: DoorVideoSessionRegistry = .shared,
        cooldownSleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        audioSessionController: AudioSessionControlling = RealAudioSessionController()
    ) {
        self.tokenManager = tokenManager
        self.gateClient = gateClient
        self.appSettings = appSettings
        self.urlSession = urlSession
        self.firstFrameTimeout = firstFrameTimeout
        self.registry = registry
        self.cooldownSleep = cooldownSleep
        self.audioSessionController = audioSessionController

        let config = Self.makeWebViewConfiguration()

        let contentController = WKUserContentController()
        config.userContentController = contentController

        self.webView = WKWebView(frame: .zero, configuration: config)
        // No white flash: `DoorVideoView` (bead gateopener-672.30) now keeps
        // this web view visible (opacity 1) from the moment it appears,
        // including before `door-video.html` has loaded, so its default
        // white background would otherwise show through briefly.
        self.webView.isOpaque = false
        self.webView.backgroundColor = .black
        self.webView.scrollView.backgroundColor = .black

        super.init()

        webView.navigationDelegate = self
        // Bead gateopener-1pm.1: required for `requestMediaCapturePermissionFor
        // :initiatedByFrame:type:decisionHandler:` (below) to ever be
        // called at all -- without a `uiDelegate`, WKWebView silently
        // denies every `getUserMedia` call rather than consulting one.
        // View-only sessions never call `getUserMedia`, so this is a no-op
        // in practice until call mode (bead 1pm.4/1pm.5) lands.
        webView.uiDelegate = self
        // Registered via a weak-referencing shim (`ScriptMessageForwarder`
        // below), NOT `self` directly: `WKUserContentController.add(_:
        // name:)` retains its handler strongly, and the content controller
        // is itself owned (via `webView.configuration`) by `webView`, which
        // `self` owns — registering `self` directly would be a permanent
        // retain cycle (`self` -> `webView` -> `contentController` ->
        // `self`) that only `removeScriptMessageHandler` breaks, which
        // nothing before this class would ever call.
        contentController.add(ScriptMessageForwarder(target: self), name: "frame")
        // Second forwarder instance (same weak-referencing shim, different
        // registered name) for the page's "diag" diagnostics channel -- see
        // `DiagScriptMessageForwarder` below and `door-video.html`'s
        // `diag()` helper. Purely additive: a page that never calls
        // `window.webkit.messageHandlers.diag.postMessage` (impossible here
        // since this handler now always exists once this initializer has
        // run) simply never triggers it.
        contentController.add(DiagScriptMessageForwarder(target: self), name: "diag")
    }

    deinit {
        // `stop()` is @MainActor and this type is always used on the main
        // actor per its own @MainActor annotation, but `deinit` itself is
        // `nonisolated` under Swift 6 — there is nothing further to release
        // here beyond what ARC already tears down. Callers are expected to
        // call `stop()` explicitly before releasing their last reference so
        // teardown (peer connection close) is deterministic rather than
        // relying on `deinit` timing.
    }

    // MARK: - start()

    /// Establishes a WebRTC session, unless one is already
    /// connecting/streaming (in which case this call is a retained no-op —
    /// `GateOpenerCore.DoorVideoSessionRetention.decision(forExistingPhase:)`
    /// applied against this instance's own `state.phase`, since a
    /// `DoorVideoSession` only ever represents one logical session slot,
    /// matching the retain-vs-replace policy `OverlayWindowController`
    /// applies to a whole session INSTANCE on macOS). `.idle` (never
    /// started) and a second `start()` after `.ended`/`.failed` both
    /// `.replace`, i.e. run a fresh session.
    ///
    /// Never throws: all failure paths are reported via `state`.
    ///
    /// - Parameter mode: `.view` (the default — every call site before bead
    ///   gateopener-1pm.4 gets IDENTICAL behavior to before this bead) or
    ///   `.call` (bead 1pm.5's Talk/Mute/Hang up UI). Assigned to `self.
    ///   mode` AFTER the `#if DEBUG` stub early-return below, specifically
    ///   so a `debugStub(mode:)` session's pre-set `mode` is never
    ///   clobbered by whatever argument a caller happens to pass here (a
    ///   caller driving a stub generally just calls `session.start()`,
    ///   same as it would for a real session) — see `debugStub`'s doc
    ///   comment.
    public func start(mode: Mode = .view) async {
        switch DoorVideoSessionRetention.decision(forExistingPhase: state.phase) {
        case .retain:
            Self.logger.notice("start() called while \(String(describing: self.state), privacy: .public); retaining existing session")
            return
        case .replace:
            break
        }

        // Reset per-session instance state so a second start() (after
        // .ended/.failed) behaves like a fresh instance would.
        hasStopped = false
        generation &+= 1
        let attempt = generation
        terminatedByUser = false
        didActivateCallAudio = false
        pageLoaded = false
        lastFrameAt = nil
        livenessTask?.cancel()
        livenessTask = nil
        // CARRY-OVER from 41m.9 review: without this reset, a replayed
        // instance that fails BEFORE this new attempt's `rtc/offer` is
        // accepted would still read the PREVIOUS attempt's `offerAccepted
        // == true`, wrongly recording a session end / starting a bogus 15s
        // busy-cooldown for an attempt that never actually occupied the
        // door's one session slot.
        offerAccepted = false
        endReason = .endedByDoorOrFailure

        #if DEBUG
        // Bead gateopener-1pm.5: an EXPLICIT `.call` argument (as opposed to
        // the default `.view` every pre-existing call site still passes)
        // must flip a debug stub's `mode` BEFORE the early-return below runs
        // its canned timeline — this is what lets `DoorVideoCoordinator
        // .startCall()` request `.call` on a stub the app's `makeSession`
        // factory built with no knowledge of which mode the coordinator
        // would eventually ask for (see `GateOpenerIOSApp`'s `makeSession`
        // closure). Guarded on `mode == .call` specifically (not "always
        // assign") so every `DoorVideoSessionCallModeTests` call site that
        // pre-configures a `.call` stub via `debugStub(mode: .call)` and
        // then calls plain `start()` (argument defaults to `.view`) is
        // UNAFFECTED — that omitted argument must never clobber the stub's
        // pre-set mode back to `.view`.
        if mode == .call {
            self.mode = mode
        }
        if let timeline = debugStubTimeline {
            await runDebugStubTimeline(timeline, attempt: attempt)
            return
        }
        #endif

        self.mode = mode

        let networkPath = await Self.currentNetworkPathDescription()
        guard isCurrent(attempt) else { return }
        diagnostics.append("[\(Self.diagTimestamp())] session start, network path: \(networkPath)")

        if mode == .call {
            // Bead gateopener-1pm.4: mic permission preflight. Checked
            // BEFORE anything else (camera discovery, page load) — a
            // `.denied` permission means WKWebView's own mic prompt would
            // be refused anyway (see `mediaCaptureDecision(type:
            // originIsOurs:)` above), so there is no reason to pay for a
            // camera-discovery round trip or a page load first.
            diagnostics.append("[\(Self.diagTimestamp())] call start")
            let permission = Self.currentRecordPermission()
            diagnostics.append("[\(Self.diagTimestamp())] mic: \(Self.recordPermissionLabel(permission))")
            if let message = Self.callPreflightMessage(for: permission) {
                state = .failed(message)
                return
            }
        }

        state = .connecting

        let endpointId: String
        do {
            endpointId = try await resolveCameraEndpointId()
        } catch DoorVideoSessionError.cameraNotFound {
            guard !isSuperseded(attempt) else { return }
            // A live discovery genuinely found no camera endpoint anywhere
            // -- this IS "No camera", the only case that message should be
            // used for. See `resolveCameraEndpointId()`'s doc comment: when
            // a camera id was already cached (from `appSettings.
            // cachedCameraEndpointId` or, failing that, `appSettings.
            // cachedGates`), this makes NO network call at all; only a
            // genuinely stale/empty cache falls through to a live discovery
            // round trip.
            state = .failed("No camera")
            return
        } catch {
            guard !isSuperseded(attempt) else { return }
            // Bead gateopener-41m.19 ROOT CAUSE fix: any OTHER failure from
            // discovery (timeout, 5xx, offline blip, token failure) is NOT
            // "no camera" -- it is a failed attempt to find out. Reporting
            // it as "No camera" is what caused three transient discovery
            // failures in a row to burn a pinned session's whole failure
            // budget. The underlying error's SANITIZED description (case
            // name / status code only, never a response body) is logged to
            // diagnostics for later triage.
            let sanitized = TokenFailureDescription.sanitizedTokenFailureDescription(error)
            diagnostics.append("[\(Self.diagTimestamp())] camera discovery failed: \(sanitized)")
            state = .failed("Could not reach door camera")
            return
        }
        guard isCurrent(attempt) else { return }
        diagnostics.append("[\(Self.diagTimestamp())] camera endpoint chosen: \(endpointId)")

        guard let pageURL = Bundle.main.url(forResource: "door-video", withExtension: "html") else {
            Self.logger.notice("door-video.html not found in bundle; DoorVideoSession cannot start")
            state = .failed("Video page unavailable")
            return
        }

        let token: String
        do {
            token = try await tokenManager.accessToken()
        } catch TokenManagerError.notConfigured {
            guard !isSuperseded(attempt) else { return }
            state = .failed("Sign-in required")
            return
        } catch {
            guard !isSuperseded(attempt) else { return }
            state = .failed("Could not get access token")
            return
        }

        guard isCurrent(attempt) else { return }

        let stunResolution = await IceServerList.resolveStunAddresses(
            host: Self.stunHost, timeout: Self.stunResolveTimeout,
            cache: StunAddressCache(defaults: SharedContainer.sharedDefaults() ?? .standard)
        )
        guard isCurrent(attempt) else { return }
        diagnostics.append("[\(Self.diagTimestamp())] \(stunResolution.summary)")
        let resolvedStunAddresses = stunResolution.addresses
        let iceServerURLs = IceServerList.urls(host: Self.stunHost, port: Self.stunPort, resolved: resolvedStunAddresses)
        let pathSummary = Self.currentPathSummary()
        Self.logger.info("STUN ICE servers: \(iceServerURLs, privacy: .public); path: \(pathSummary, privacy: .public)")

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Never overwrite an un-resumed continuation (it would leak).
            // Unreachable today (stop() resumes+nils it and a stale attempt
            // exits at the guard above), kept as a belt-and-braces invariant.
            self.pageLoadContinuation?.resume()
            self.pageLoadContinuation = continuation
            self.webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent())
        }

        guard isCurrent(attempt) else { return }
        pageLoaded = true

        // Diagnostics only (bead gateopener-672.27): log the array exactly
        // as it is about to be injected into the page, whatever upstream
        // logic (`IceServerList.resolveStunAddresses`/`IceServerList.urls`,
        // moved to Core in gateopener-6s8.5) produced it. This never reads
        // or duplicates that logic, only the resulting variable.
        diagnostics.append("[\(Self.diagTimestamp())] injecting ICE servers: \(iceServerURLs)")

        do {
            try await injectIceServers(iceServerURLs, mode: mode)
        } catch {
            guard !isSuperseded(attempt) else { return }
            hangUpPageIfNeeded()
            state = .failed("Video page failed to load")
            return
        }

        guard isCurrent(attempt) else { return }

        if mode == .call {
            // Bead gateopener-1pm.4: activate the call's AVAudioSession
            // BEFORE negotiation — `startNegotiation()` is what triggers
            // `getUserMedia`/mic acquisition inside the page.
            activateCallAudioSession()
        }

        let offerSDP: String
        do {
            offerSDP = try await startNegotiation()
        } catch {
            guard !isSuperseded(attempt) else { return }
            hangUpPageIfNeeded()
            if let micMessage = Self.failureMessage(forNegotiationError: error) {
                // Bead gateopener-1pm.4: a "mic:" rejection means door-
                // video.html's negotiate() failed to acquire the microphone
                // and returned BEFORE any RTCPeerConnection/rtc-offer
                // existed — never fall through to
                // DoorVideoNegotiationFailure.userMessage(for:), which
                // would misreport this as an ICE/network failure.
                state = .failed(micMessage)
                return
            }
            let message = DoorVideoNegotiationFailure.userMessage(for: error)
            diagnostics.append("[\(Self.diagTimestamp())] gathering failed: \(message)")
            state = .failed(message)
            return
        }

        guard isCurrent(attempt) else { return }

        // Wait out any remaining door-busy cooldown from a PRIOR session in
        // this process (see `DoorVideoBusyPolicy`/`DoorVideoSessionRegistry`)
        // before issuing the offer PUT at all. `state` stays `.connecting`
        // throughout — mirrors macOS's `DoorVideoSession.start()` exactly.
        await waitOutCooldownIfNeeded(attempt: attempt)

        // `stop()` may have been called while sleeping out the cooldown
        // above — no offer PUT may be sent in that case.
        guard isCurrent(attempt) else { return }

        guard let answerSDP = await exchangeOffer(endpointId: endpointId, token: token, sdp: offerSDP, attempt: attempt) else {
            return
        }

        guard isCurrent(attempt) else { return }

        do {
            try await applyAnswer(answerSDP)
        } catch {
            guard !isSuperseded(attempt) else { return }
            hangUpPageIfNeeded()
            state = .failed("Could not apply video answer")
            return
        }

        guard isCurrent(attempt) else { return }

        // Bead gateopener-1pm.4: `.view` -- BYTE-FOR-BYTE the existing
        // behavior (recvonly + muted <video> never plays audible sound, but
        // the session categorizes itself as ambient anyway so it can NEVER
        // interrupt the operator's own music/podcast — the audio session
        // route is otherwise left entirely alone). `.call`'s audio session
        // was already activated (`.playAndRecord`/`.voiceChat`) above,
        // BEFORE negotiation — re-applying `.view`'s `.ambient` plan here
        // would wrongly revert an in-progress call's audio route the
        // instant it connects, so this is skipped for `.call` entirely;
        // that session's audio session is restored to `.ambient` only at
        // its terminal transition (`restoreAmbientAudioSessionIfNeeded()`).
        if mode == .view {
            try? audioSessionController.apply(Self.audioSessionPlan(for: .view))
        }

        sessionStartedAt = Date()
        startLivenessWatchdog(attempt: attempt)
    }

    /// `start()`'s offer step: the answer SDP, or `nil` if `start()` must give
    /// up (with `state` already set where appropriate). `internal` so tests can
    /// drive it with a stubbed `urlSession`.
    func exchangeOffer(endpointId: String, token: String, sdp offerSDP: String, attempt: UInt64) async -> String? {
        do {
            return try await putOfferWithRetry(endpointId: endpointId, token: token, sdp: offerSDP, attempt: attempt)
        } catch is CancellationError {
            // Stopped or superseded around the short-cooldown fallback: the
            // session already reached its terminal state, so touch nothing.
            return nil
        } catch let DoorVideoSessionError.offer(outcome) {
            guard !isSuperseded(attempt) else { return nil }
            Self.logger.error("rtc/offer failed: \(String(describing: outcome), privacy: .public)")
            // Bead gateopener-41m.19 STEP 3: a 404/410 means the door/cloud
            // no longer recognizes this endpoint id at all -- clear the
            // cache so the NEXT session rediscovers rather than repeatedly
            // retrying a dead id. Deliberately NOT done for `.doorBusy`
            // (500, a normal transient condition), `.timedOut`, or
            // `.network` -- see `shouldInvalidateCachedCamera(forHTTPStatus:)`'s
            // doc comment.
            if case .serverError(let status) = outcome, Self.shouldInvalidateCachedCamera(forHTTPStatus: status) {
                appSettings.cachedCameraEndpointId = nil
            }
            let message = DoorVideoBusyPolicy.failureMessage(for: outcome)
            hangUpPageIfNeeded()
            state = .failed(message)
            return nil
        } catch {
            guard !isSuperseded(attempt) else { return nil }
            Self.logger.error("rtc/offer failed after retry: \(String(describing: error), privacy: .public)")
            hangUpPageIfNeeded()
            state = .failed("Could not reach door camera")
            return nil
        }
    }

    // MARK: - stop()

    /// Tears down the peer connection and blanks the page so no session or
    /// decoder leaks. Idempotent: safe to call multiple times, and safe to
    /// call even if `start()` was never called or is still in flight.
    public func stop() {
        guard !hasStopped else { return }
        hasStopped = true
        // Bead gateopener-1pm.4: recorded BEFORE `state` is assigned below,
        // so the `state.didSet` terminal-transition choke point's "hang up
        // (user)" diagnostic line reflects THIS call as the cause — see
        // that `case`'s doc comment.
        terminatedByUser = true
        switch state {
        case .idle, .connecting, .streaming:
            endReason = .closedByClient
        case .ended, .failed:
            break
        }
        cooldownUntil = nil

        diagnostics.append("[\(Self.diagTimestamp())] terminal reason: stopped")
        persistDiagnostics()

        livenessTask?.cancel()
        livenessTask = nil

        pageLoadContinuation?.resume()
        pageLoadContinuation = nil

        // Close the page's peer connection, then blank it (see
        // `closePageThenBlank`). With no loaded page there is nothing to
        // close, so blank at once.
        webView.navigationDelegate = nil
        if pageLoaded {
            pageLoaded = false
            closePageThenBlank()
        } else {
            Self.blank(webView)
        }

        webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "diag")

        if case .failed = state {
            // Preserve a failure reason already reported rather than
            // clobbering it with a generic "ended".
            return
        }
        state = .ended
    }

    /// Starts the page's close synchronously, then blanks the page when that
    /// call completes or after `pageCloseTimeout`, whichever is first, once.
    /// Both closures hold `webView` strongly, so it outlives this session if
    /// need be; `self` is weak. A `start()` since `stop()` owns the web view,
    /// so the blank is then skipped.
    private func closePageThenBlank() {
        let webView = self.webView
        let diagnostics = self.diagnostics
        let stoppedGeneration = generation
        var finished = false
        let finish: @MainActor (String) -> Void = { [weak self] outcome in
            guard !finished else { return }
            finished = true
            Self.logPageClose(outcome, to: diagnostics)
            if let self, self.generation != stoppedGeneration { return }
            Self.blank(webView)
        }

        webView.evaluateJavaScript(Self.pageCloseJS) { _, _ in
            finish("page close: done")
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.pageCloseTimeout)
            finish("page close: timed out after 500ms")
        }
    }

    private static func blank(_ webView: WKWebView) {
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// Appends the late "page close" line and re-persists. If a newer session
    /// has persisted since, only this session's history block is updated, so
    /// its "last session" log is not overwritten.
    private static func logPageClose(_ outcome: String, to diagnostics: VideoDiagnostics) {
        let defaults = SharedContainer.sharedDefaults() ?? .standard
        let isStillLast = VideoDiagnostics.loadLast(from: defaults) == diagnostics.text
        diagnostics.append("[\(diagTimestamp())] \(outcome)")
        if isStillLast {
            diagnostics.persist(to: defaults)
        } else {
            VideoDiagnostics.appendToHistory(
                id: diagnostics.id, startedAt: diagnostics.startedAt,
                sessionLog: diagnostics.text, to: defaults
            )
        }
    }

    // MARK: - Call-mode page bridging (bead gateopener-1pm.5)

    /// Thin bridge to `door-video.html`'s `window.setMicEnabled(enabled)`
    /// (bead gateopener-1pm.3): toggles the acquired mic track's `.enabled`
    /// flag without touching the peer connection or renegotiating. Called by
    /// `DoorVideoCoordinator.setMicMuted(_:)`. A no-op for `.view` sessions
    /// (no mic was ever acquired) and effectively a no-op for a DEBUG
    /// `debugStub` session too (no real page was ever loaded, so this fires
    /// a harmless `callAsyncJavaScript` against a blank `WKWebView`, caught
    /// by `try?`).
    public func setMicEnabled(_ enabled: Bool) {
        guard mode == .call else { return }
        Task { [weak webView] in
            guard let webView else { return }
            _ = try? await webView.callAsyncJavaScript(
                "if (window.setMicEnabled) { window.setMicEnabled(\(enabled)); }",
                contentWorld: .page
            )
        }
    }

    /// Thin, semantically-named alias for `stop()` (bead gateopener-1pm.5),
    /// used by `DoorVideoCoordinator.hangUp()` — identical behavior (tears
    /// down the peer connection via `window.hangUp()`/`Self.teardownJS`,
    /// stopping any acquired mic track, and transitions to `.ended`, or
    /// preserves an already-reported `.failed`), just named for the explicit
    /// call-hang-up call site rather than the generic "stop this session"
    /// one every other teardown path already uses.
    public func hangUp() {
        stop()
    }

    // MARK: - Camera endpoint selection

    /// Selects the door camera endpoint id, in this order (bead
    /// gateopener-41m.19, replacing the earlier `cachedGates`-first policy
    /// that could never actually hit — see `resolveCameraEndpointId(cachedId:
    /// cachedEndpoints:discover:persist:)`'s doc comment for the full
    /// rationale):
    ///
    ///  1. `appSettings.cachedCameraEndpointId`, if non-`nil` — a camera id
    ///     a PAST session already discovered and persisted. Zero network
    ///     calls.
    ///  2. `appSettings.cachedGates` — the filtered gate-candidate cache
    ///     (harmless to keep checking; see the seam's doc comment for why
    ///     this can never actually match in practice, but it costs nothing
    ///     and a future relaxation of `candidateGates` filtering could make
    ///     it match).
    ///  3. A live `gateClient.discover(aptId: nil)` round trip. On success,
    ///     the found id is persisted to `appSettings.cachedCameraEndpointId`
    ///     so the NEXT session (in this run or a future one) skips this
    ///     round trip entirely.
    ///
    /// Delegates the actual ordering/persistence logic to the static,
    /// network/WKWebView-free seam below so it is directly unit-testable.
    private func resolveCameraEndpointId() async throws -> String {
        try await Self.resolveCameraEndpointId(
            cachedId: appSettings.cachedCameraEndpointId,
            cachedEndpoints: appSettings.cachedGates,
            discover: { try await self.gateClient.discover(aptId: nil) },
            persist: { self.appSettings.cachedCameraEndpointId = $0 }
        )
    }

    /// Pure(ish) ordering seam backing `resolveCameraEndpointId()`, factored
    /// out so a test can exercise it with a canned `cachedId`/`cachedEndpoints`
    /// and an injected `discover`/`persist` closure — no network, no
    /// `WKWebView`, no real `AppSettings`.
    ///
    /// - Parameters:
    ///   - cachedId: `appSettings.cachedCameraEndpointId` at call time. When
    ///     non-`nil`, this is returned IMMEDIATELY with zero calls to
    ///     `discover`/`persist` — this is the whole point of the cache (bead
    ///     gateopener-41m.19's field report: every video session was paying
    ///     for a live discovery round trip, and any transient discovery
    ///     failure was being reported as "No camera").
    ///   - cachedEndpoints: `appSettings.cachedGates` at call time — checked
    ///     SECOND, only when `cachedId == nil`. Kept for parity with the
    ///     pre-existing behavior and because it costs nothing, but as of this
    ///     bead's root-cause finding this can never actually contain a camera
    ///     match in production: `GateController.performFirstTimeSetup`/
    ///     `refreshGates` only ever assign it `GateClient.candidateGates(from:)`
    ///     output, which is filtered to power-controller/`LOCK_GENERIC`
    ///     endpoints and therefore excludes the camera's `VIP`-suffixed id.
    ///   - discover: Performs a live discovery round trip. Called ONLY when
    ///     neither `cachedId` nor `cachedEndpoints` yields a match.
    ///   - persist: Called with the discovered camera endpoint id
    ///     immediately after a SUCCESSFUL `discover` match, before returning
    ///     — writes `appSettings.cachedCameraEndpointId` in the real caller.
    ///     NEVER called when `discover` throws, and NEVER called when
    ///     `discover` succeeds but finds no camera (that path throws
    ///     `DoorVideoSessionError.cameraNotFound` instead, leaving any
    ///     existing cached value untouched).
    /// - Throws: Whatever `discover` throws, propagated unchanged (nothing is
    ///   persisted in that case); or `DoorVideoSessionError.cameraNotFound` if
    ///   `discover` succeeds but no endpoint matches
    ///   `findCameraEndpointId(in:)` (nothing is persisted in that case
    ///   either).
    static func resolveCameraEndpointId(
        cachedId: String?,
        cachedEndpoints: [Endpoint],
        discover: () async throws -> [Endpoint],
        persist: (String) -> Void
    ) async throws -> String {
        if let cachedId {
            return cachedId
        }
        if let cached = findCameraEndpointId(in: cachedEndpoints) {
            return cached
        }

        let endpoints = try await discover()
        guard let found = findCameraEndpointId(in: endpoints) else {
            throw DoorVideoSessionError.cameraNotFound
        }
        persist(found)
        return found
    }

    /// Pure lookup shared by both the cache-check and live-discovery paths
    /// of `resolveCameraEndpointId()`: `friendlyName` containing "entry"
    /// (case-insensitive) takes priority; otherwise the first endpoint
    /// whose id ends with `cameraEndpointIdSuffix`.
    private static func findCameraEndpointId(in endpoints: [Endpoint]) -> String? {
        if let byName = endpoints.first(where: {
            $0.friendlyName.range(of: Self.cameraFriendlyNameHint, options: .caseInsensitive) != nil
        }) {
            return byName.endpointId
        }
        if let byId = endpoints.first(where: { Self.endpointIdMatchesCameraSuffix($0.endpointId) }) {
            return byId.endpointId
        }
        return nil
    }

    /// Robustly test whether `endpointId`'s final `_`-separated component
    /// case-insensitively equals `cameraEndpointIdSuffix`. Mirrors macOS's
    /// `DoorVideoSession.endpointIdMatchesCameraSuffix` exactly.
    private static func endpointIdMatchesCameraSuffix(_ endpointId: String) -> Bool {
        let trimmed = endpointId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastComponent = trimmed.components(separatedBy: "_").last else { return false }
        return lastComponent.caseInsensitiveCompare(cameraEndpointIdSuffix) == .orderedSame
    }

    /// One-shot, cheap `NWPath` snapshot for the ICE-server log line only
    /// (optional per this bead's brief). `NWPathMonitor.currentPath` is a
    /// synchronous, non-blocking read of whatever path the monitor already
    /// knows about at construction time — unlike `NWPathMonitorReachability`
    /// (this app's long-lived reachability source elsewhere), there is no
    /// `start(queue:)`/handler/wait here, so this can safely run on the
    /// main actor inside `start()`.
    private static func currentPathSummary() -> String {
        let path = NWPathMonitor().currentPath
        return "ipv4=\(path.supportsIPv4) ipv6=\(path.supportsIPv6)"
    }

    // MARK: - Page bridging (all async calls MUST use callAsyncJavaScript,
    // never evaluateJavaScript — see the GOTCHA in the type doc comment)

    /// Injects `window.__ICE_SERVERS__` and, for a `.call` session,
    /// `window.__CALL_MODE__ = true` — in the SAME script, before
    /// `startNegotiation()` is ever called (bead gateopener-1pm.4's STEP 1:
    /// `door-video.html`'s `negotiate()` reads `window.__CALL_MODE__` at
    /// the very top, so it must be set before that function runs).
    /// `window.__CALL_MODE__` is left UNSET (not even `false`) for `.view`,
    /// matching `negotiate()`'s own `window.__CALL_MODE__ === true` check
    /// — `undefined === true` is `false`, so this is behaviorally identical
    /// to the pre-1pm.4 injection for every existing `.view` call site.
    private func injectIceServers(_ iceServerURLs: [String], mode: Mode) async throws {
        let jsArray = iceServerURLs.map { "\"\($0)\"" }.joined(separator: ",")
        var js = "window.__ICE_SERVERS__ = [\(jsArray)];"
        if mode == .call {
            js += " window.__CALL_MODE__ = true;"
        }
        _ = try await webView.callAsyncJavaScript(js, contentWorld: .page)
    }

    /// Calls `door-video.html`'s `window.startNegotiation()` exactly ONCE
    /// per session attempt — CARRY-OVER item 1 from the 1pm.3 review:
    /// `negotiate()` (the page's own function this calls into) is NOT
    /// safe to invoke twice against the same loaded page (a second call
    /// would overwrite `window.__state.micStream`/`.pc` without stopping
    /// the first attempt's mic track/peer connection). This is guaranteed
    /// here by TWO independent things, not by any guard inside this
    /// function itself: (1) `start(mode:)` calls this AT MOST once per
    /// invocation — there is only one call site, and no retry loop wraps
    /// it; (2) `DoorVideoSessionRetention.decision(forExistingPhase:)` at
    /// the top of `start(mode:)` makes a second, overlapping `start()`
    /// call on the SAME instance a no-op `.retain` while `.connecting`/
    /// `.streaming`, so this function can never be re-entered concurrently
    /// either. A LATER `start()` call (after `.ended`/`.failed`) is safe
    /// because it always `loadFileURL`s `door-video.html` again FIRST — a
    /// fresh page load resets ALL of the page's JS globals, so the next
    /// `startNegotiation()` call runs against a brand-new, unused page,
    /// never the one a previous attempt already called this on.
    private func startNegotiation() async throws -> String {
        let raw = try await webView.callAsyncJavaScript(
            "return await window.startNegotiation();",
            contentWorld: .page
        )
        guard let sdp = raw as? String, !sdp.isEmpty else {
            throw DoorVideoSessionError.negotiationFailed
        }
        let candidateCount = sdp.components(separatedBy: "a=candidate:").count - 1
        Self.logger.notice("offer SDP ready: \(sdp.count) chars, \(candidateCount, privacy: .public) ICE candidates")
        return sdp
    }

    private func applyAnswer(_ answerSDP: String) async throws {
        // Escape backslashes/backticks/`$` so the SDP can be embedded in a
        // JS template literal without breaking out of it or triggering
        // template-literal interpolation.
        let escaped = answerSDP
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        let js = "return await window.applyAnswer(`\(escaped)`);"
        _ = try await webView.callAsyncJavaScript(js, contentWorld: .page)
    }

    /// Consults `registry.waitBeforeOffer()` and, if positive, sets
    /// `cooldownUntil` to the resulting deadline and sleeps it out via the
    /// injected `cooldownSleep` closure before returning — a dedicated,
    /// `WKWebView`-free seam (bead gateopener-41m.9) factored out of
    /// `start()` so it can be exercised directly by a test (with a fake
    /// `registry`/`cooldownSleep`) without driving the rest of `start()`'s
    /// WKWebView/network pipeline.
    ///
    /// `cooldownUntil` is set BEFORE the sleep and cleared in a `defer` (so
    /// it is also cleared if `cooldownSleep` throws, e.g. a cancelled
    /// `Task.sleep` from `stop()` racing this wait) — a `stop()` called
    /// during the wait leaves no stale `cooldownUntil` behind, and the
    /// caller's own `guard !hasStopped` immediately after this returns is
    /// what prevents the offer PUT itself from ever being sent in that case.
    /// `state` is left untouched here — it stays whatever the caller already
    /// set it to (`.connecting`) — this is not a new user-visible phase.
    ///
    /// `internal` (not `private`) so `@testable import GateOpener` test
    /// targets can call it directly.
    func waitOutCooldownIfNeeded(attempt: UInt64? = nil) async {
        let attempt = attempt ?? generation
        let cooldown = registry.waitBeforeOffer()
        guard cooldown > .zero else { return }

        let seconds = Self.seconds(cooldown)
        diagnostics.append("[\(Self.diagTimestamp())] door-busy cooldown wait: \(seconds)s (\(registry.lastSessionEndReason.diagLabel))")
        await sleepShowingCooldown(cooldown, attempt: attempt)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Publishes `cooldownUntil` (the UI countdown) for the length of one
    /// sleep via `cooldownSleep`.
    private func sleepShowingCooldown(_ cooldown: Duration, attempt: UInt64) async {
        cooldownUntil = Date().addingTimeInterval(Self.seconds(cooldown))
        // Only clear if no newer start() has begun: a superseded attempt
        // resuming here must not wipe the NEW attempt's cooldownUntil.
        defer { if attempt == generation { cooldownUntil = nil } }
        try? await cooldownSleep(cooldown)
    }

    /// Calls `door-video.html`'s `window.ensurePlaying()` and appends the
    /// returned status string ("playing"/"resumed"/"rejected:<name>"/
    /// "no-video") to `diagnostics` (bead gateopener-672.30). Fire-and-
    /// forget: failures (e.g. the page not loaded yet) are swallowed since
    /// this is a best-effort nudge, never load-bearing for the session
    /// itself succeeding or failing.
    private func callEnsurePlaying() {
        let attempt = generation
        Task { [weak self] in
            guard let self else { return }
            let result = try? await self.webView.callAsyncJavaScript(
                "return await window.ensurePlaying ? await window.ensurePlaying() : \"no-fn\";",
                contentWorld: .page
            )
            let status = (result as? String) ?? "unavailable"
            guard !self.isSuperseded(attempt) else { return }
            self.diagnostics.append("[\(Self.diagTimestamp())] ensurePlaying: \(status)")
        }
    }

    /// Called by `DoorVideoView.onAppear` (bead gateopener-672.30) so a
    /// view that re-appears while a session is already `.streaming` (e.g.
    /// navigating away and back) gets the same defensive `ensurePlaying()`
    /// nudge as the initial transition into `.streaming` — see that
    /// `didSet` case above. A no-op for every other state: `.idle`/
    /// `.connecting` have no page loaded yet (or no video track applied
    /// yet) to nudge, and `.ended`/`.failed` have already torn the page
    /// down, so calling `ensurePlaying()` there would be meaningless.
    public func ensurePlayingFromHost() {
        guard state == .streaming else { return }
        callEnsurePlaying()
    }

    // MARK: - Call mode (bead gateopener-1pm.4)

    /// The `AVAudioSession` category/mode/options a session of the given
    /// `Mode` should be running under. Pure (no `AVAudioSession` call, no
    /// side effect) so it is directly unit-testable; `activateCallAudioSession()`/
    /// `restoreAmbientAudioSessionIfNeeded()` below are the only two call
    /// sites that actually APPLY a plan, via `audioSessionController`.
    public struct AudioSessionPlan: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    /// - `.view`: `.ambient` / `.default` / no options — BYTE-FOR-BYTE the
    ///   category this type has always set on a successful view session
    ///   (recvonly + muted `<video>` never plays audible sound, but the
    ///   session categorizes itself as ambient anyway so it can NEVER
    ///   interrupt the operator's own music/podcast).
    /// - `.call`: `.playAndRecord` / `.voiceChat` / `[.defaultToSpeaker,
    ///   .allowBluetoothHFP]` — a call is a genuine two-way voice call and
    ///   DELIBERATELY interrupts/ducks whatever the operator was playing,
    ///   the same way a phone call would. `.voiceChat` biases the system's
    ///   echo cancellation/gain for a voice conversation over a small
    ///   speaker; `.defaultToSpeaker` keeps output on the phone's speaker
    ///   rather than the earpiece unless a headset/Bluetooth device is
    ///   attached; `.allowBluetoothHFP` lets a paired Bluetooth headset
    ///   carry both directions.
    static func audioSessionPlan(for mode: Mode) -> AudioSessionPlan {
        switch mode {
        case .view:
            return AudioSessionPlan(category: .ambient, mode: .default, options: [])
        case .call:
            return AudioSessionPlan(category: .playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        }
    }

    /// Applies `.call`'s `AudioSessionPlan` and activates the audio session
    /// — called from `start(mode:)` BEFORE `startNegotiation()` (which is
    /// what triggers `getUserMedia`/mic acquisition inside the page). A
    /// no-op for `.view`. Errors are swallowed (`try?`), matching the
    /// pre-1pm.4 `.ambient` line's own style — an `AVAudioSession` failure
    /// here is rare and not worth failing the whole call over; the mic
    /// permission preflight already ran, so `getUserMedia` itself is what
    /// would actually surface a real problem.
    ///
    /// FIX (reviewer-flagged gap): sets `didActivateCallAudio = true` after
    /// the (swallowed) activation attempt, regardless of whether it
    /// actually succeeded — this flag, not `mode == .call` alone, is what
    /// `restoreAmbientAudioSessionIfNeeded()` now consults, so a `.call`
    /// session that never reaches this method (a denied mic preflight,
    /// "No camera"/"Sign-in required", an `injectIceServers` failure, or
    /// `stop()` landing before this call) never has its (nonexistent)
    /// activation "restored".
    private func activateCallAudioSession() {
        guard mode == .call else { return }
        try? audioSessionController.apply(Self.audioSessionPlan(for: .call))
        try? audioSessionController.setActive(true, options: [])
        didActivateCallAudio = true
    }

    /// Restores `.ambient`/inactive — called from the `state.didSet`
    /// terminal-transition choke point (see that `case`'s doc comment),
    /// which is what guarantees this runs on EVERY terminal transition of a
    /// `.call` session (`stop()`, the liveness watchdog, a first-frame
    /// failure, an offer failure, an `applyAnswer` failure, or the mic
    /// preflight itself). A no-op for `.view` (that mode's audio session is
    /// never activated in the first place, so there is nothing to restore).
    ///
    /// FIX (reviewer-flagged gap): also a no-op unless `didActivateCallAudio`
    /// is `true` — a `.call` session that never reached
    /// `activateCallAudioSession()` (denied mic preflight, "No camera"/
    /// "Sign-in required", an `injectIceServers` failure, `stop()` before
    /// activation) must not apply/deactivate an audio session it never
    /// activated. The flag is cleared to `false` right after doing the
    /// restore, which is what guarantees this (and the "hang up (…)" diag
    /// line, gated on the same flag at its own call site above) runs AT
    /// MOST once per activation even if a SECOND terminal transition fires
    /// later on the same attempt (e.g. `stop()` racing `startNegotiation()`,
    /// whose pending `await` then throws into a `.failed(...)` catch —
    /// `state.didSet` firing twice for what is really one hang-up).
    private func restoreAmbientAudioSessionIfNeeded() {
        guard mode == .call, didActivateCallAudio else { return }
        try? audioSessionController.apply(Self.audioSessionPlan(for: .view))
        try? audioSessionController.setActive(false, options: [.notifyOthersOnDeactivation])
        didActivateCallAudio = false
    }

    /// Whether a `.call` session should even attempt to load `door-
    /// video.html` given the CURRENT microphone permission state.
    ///
    /// - `.denied`: `"Microphone access is off in Settings"` — the ONLY
    ///   case `start(mode:)` fails BEFORE loading the page at all.
    /// - `.undetermined`: `nil` — let the system's own prompt (surfaced via
    ///   `WKUIDelegate.requestMediaCapturePermissionFor:` once the page
    ///   calls `getUserMedia`) ask the user.
    /// - `.granted`: `nil` — proceed normally.
    ///
    /// Pure: takes the permission value as a plain argument (rather than
    /// reading `AVAudioApplication.shared` itself) so it is directly
    /// unit-testable without a real audio session.
    static func callPreflightMessage(for permission: AVAudioApplication.recordPermission) -> String? {
        switch permission {
        case .denied:
            return "Microphone access is off in Settings"
        case .undetermined, .granted:
            return nil
        @unknown default:
            return nil
        }
    }

    /// The CURRENT microphone permission, preferring
    /// `AVAudioApplication.shared.recordPermission` (iOS 17+; this app's
    /// deployment target is iOS 18 per `Package.swift`, so this is always
    /// the branch taken in practice) and falling back to the deprecated
    /// `AVAudioSession.sharedInstance().recordPermission` only for a
    /// hypothetical lower deployment target — kept per this bead's brief
    /// for documentation/forward-compatibility, though unreachable under
    /// this package's actual minimum.
    static func currentRecordPermission() -> AVAudioApplication.recordPermission {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .undetermined
        @unknown default: return .undetermined
        }
    }

    /// The exact diagnostics-line label for a
    /// `AVAudioApplication.recordPermission` value: `"granted"`/`"denied"`/
    /// `"undetermined"`.
    static func recordPermissionLabel(_ permission: AVAudioApplication.recordPermission) -> String {
        switch permission {
        case .granted: return "granted"
        case .denied: return "denied"
        case .undetermined: return "undetermined"
        @unknown default: return "undetermined"
        }
    }

    /// Does `error` (a `startNegotiation()` JS-throw surfaced through
    /// WKWebView's async-JS bridging) indicate `door-video.html`'s
    /// mic-acquisition failure (`throw negotiationError("mic-error", "mic:
    /// " + name)` — see that file's `negotiate()`) rather than a network/
    /// ICE failure? Checked FIRST in `start(mode:)`'s `startNegotiation()`
    /// catch block, before falling through to `DoorVideoNegotiationFailure.
    /// userMessage(for:)` — a mic failure happens BEFORE any
    /// `RTCPeerConnection`/`rtc/offer` exists, so it must never be
    /// misreported as an ICE/network message.
    ///
    /// Uses the SAME description-join technique as
    /// `DoorVideoNegotiationFailure.userMessage(for:)` (mirrored here, not
    /// shared, since this decision is iOS-call-mode-specific and out of
    /// scope for the macOS-shared `GateOpenerCore` type).
    ///
    /// - Returns: `"Microphone not available"` if `error`'s details contain
    ///   `"mic:"` (case-insensitive); `nil` otherwise, in which case the
    ///   caller falls through to `DoorVideoNegotiationFailure.userMessage
    ///   (for:)`.
    static func failureMessage(forNegotiationError error: Error) -> String? {
        let nsError = error as NSError
        let details = ([nsError.localizedDescription, String(describing: error)]
            + nsError.userInfo.values.map(String.init(describing:)))
            .joined(separator: " ")
            .lowercased()
        guard details.contains("mic:") else { return nil }
        return "Microphone not available"
    }

    /// The JS invoked on every terminal transition (`stop()`,
    /// `performLivenessTeardown(reason:)`, `hangUpPageIfNeeded()`):
    /// prefers `window.hangUp()` (stops the mic track, then does everything
    /// `closeSession()` does) over `window.closeSession()` directly, so a
    /// `.call` session's recording indicator clears on EVERY terminal
    /// path — not just `stop()`, which is all `closeSession()`-only
    /// teardown covered before this bead. `window.hangUp` is
    /// unconditionally defined once `door-video.html` has loaded (bead
    /// gateopener-1pm.3), so the `closeSession`/`null` fallbacks only
    /// matter defensively. BEHAVIORALLY IDENTICAL to the pre-existing
    /// `closeSession()`-only line for a `.view` session (no mic track was
    /// ever acquired, so `hangUp()`'s extra track-stop step is a no-op
    /// there).
    private static let teardownJS = "return window.hangUp ? window.hangUp() : (window.closeSession ? window.closeSession() : null);"

    /// Bead gateopener-1pm.4, CARRY-OVER item 1 from the 1pm.3 review:
    /// fire-and-forget best-effort teardown (mirroring `stop()`'s/
    /// `performLivenessTeardown`'s own Task: `markClosing()` then
    /// `Self.teardownJS`), called from a `.call` session's early-return
    /// `.failed(...)` paths inside `start(mode:)` that otherwise never tore
    /// down the page at all before this bead (`injectIceServers` failure,
    /// a `startNegotiation()` rejection — mic-prefixed or not, an
    /// `rtc/offer` failure, an `applyAnswer` failure). Without this, a mic
    /// track acquired earlier in THIS attempt (or a peer connection opened
    /// by `startNegotiation()`) keeps running/open until a LATER `stop()`/
    /// new `start()` call, leaving the recording indicator lit. A no-op for
    /// `.view`, and harmless even when nothing was actually acquired yet
    /// (`window.hangUp()`/`window.closeSession()` are both idempotent
    /// no-ops against a `null` `pc`/`micStream`).
    private func hangUpPageIfNeeded() {
        guard mode == .call else { return }
        Task { [weak webView] in
            guard let webView else { return }
            _ = try? await webView.callAsyncJavaScript(
                "if (window.markClosing) { window.markClosing(); }",
                contentWorld: .page
            )
            _ = try? await webView.callAsyncJavaScript(Self.teardownJS, contentWorld: .page)
        }
    }

    // MARK: - Liveness watchdog

    /// The three-way (four-way counting `.keepGoing`) liveness decision,
    /// returned by the pure `livenessVerdict(elapsedSinceStart:
    /// sinceLastFrame:hardTimeout:plateau:firstFrameTimeout:)` function
    /// below so it can be unit-tested without a `WKWebView`.
    enum LivenessVerdict: Equatable {
        /// No terminal condition met yet; keep polling.
        case keepGoing
        /// `elapsedSinceStart >= hardTimeout`. Ends in `.ended` (the door's
        /// own ~28-30s window, or the backstop, is a normal end).
        case endedHardTimeout
        /// A frame HAS arrived before, but none for >= `plateau`. Ends in
        /// `.ended` (a genuine stall of an established stream is also a
        /// normal end).
        case endedStall
        /// NO frame has EVER arrived and `elapsedSinceStart >=
        /// firstFrameTimeout`. Ends in `.failed("No video from door
        /// camera")` — the rtc/offer succeeded but the door never actually
        /// sent media, which is an error, not a normal end.
        case failedNoFirstFrame
    }

    /// Pure decision function backing `startLivenessWatchdog()`'s per-tick
    /// logic — kept free of `self`/`WKWebView` so it can be exhaustively
    /// unit-tested.
    ///
    /// Precedence when more than one condition is simultaneously true:
    /// **hard timeout > no-first-frame > stall.** In practice hard timeout
    /// (35s) and no-first-frame (10s) can only coincide if `firstFrameTimeout
    /// >= hardTimeout` (not the production configuration), and stall
    /// requires a frame to have already arrived (so it can never coincide
    /// with no-first-frame); the explicit ordering below is what makes that
    /// guarantee hold regardless of how the two timeouts are configured.
    ///
    /// - Parameters:
    ///   - elapsedSinceStart: `now - sessionStartedAt`.
    ///   - sinceLastFrame: `now - lastFrameAt`, or `nil` if no frame has ever
    ///     arrived.
    ///   - hardTimeout: The absolute session-length backstop.
    ///   - plateau: How long with no new frame (after at least one frame
    ///     arrived) before a stall is declared.
    ///   - firstFrameTimeout: How long with no frame EVER arriving before the
    ///     session is declared failed.
    static func livenessVerdict(
        elapsedSinceStart: TimeInterval,
        sinceLastFrame: TimeInterval?,
        hardTimeout: TimeInterval,
        plateau: TimeInterval,
        firstFrameTimeout: TimeInterval
    ) -> LivenessVerdict {
        if elapsedSinceStart >= hardTimeout {
            return .endedHardTimeout
        }
        guard let sinceLastFrame else {
            // No frame has ever arrived.
            if elapsedSinceStart >= firstFrameTimeout {
                return .failedNoFirstFrame
            }
            return .keepGoing
        }
        if sinceLastFrame >= plateau {
            return .endedStall
        }
        return .keepGoing
    }

    /// Watches for new "frame" messages (see `userContentController(_:
    /// didReceive:)` below) and ends the session on a stall
    /// (`plateauInterval` with no new frame), the hard timeout, or (bead
    /// gateopener-41m.8) a first-frame timeout — NEVER on ICE connection
    /// state, per this type's doc comment and bd memory
    /// `gateopener-live-video-architecture` (ICE can stay "connected" for
    /// ~10s after the door actually stops sending media).
    private func startLivenessWatchdog(attempt: UInt64) {
        livenessTask = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
                guard let self, self.isCurrent(attempt) else { return }

                guard let startedAt = self.sessionStartedAt else { continue }
                let now = Date()
                let elapsedSinceStart = now.timeIntervalSince(startedAt)
                let sinceLastFrame = self.lastFrameAt.map { now.timeIntervalSince($0) }

                let verdict = Self.livenessVerdict(
                    elapsedSinceStart: elapsedSinceStart,
                    sinceLastFrame: sinceLastFrame,
                    hardTimeout: Self.hardTimeout,
                    plateau: Self.plateauInterval,
                    firstFrameTimeout: self.firstFrameTimeout
                )

                switch verdict {
                case .keepGoing:
                    continue
                case .endedHardTimeout:
                    Self.logger.notice("hard timeout (\(Self.hardTimeout, privacy: .public)s) reached; ending session")
                    self.endDueToLiveness(reason: "hard timeout after \(Self.hardTimeout)s")
                    return
                case .endedStall:
                    Self.logger.notice("no new frame for \(Self.plateauInterval, privacy: .public)s; ending session (stall)")
                    self.endDueToLiveness(reason: "stall after \(Self.plateauInterval)s")
                    return
                case .failedNoFirstFrame:
                    Self.logger.notice("no first frame after \(self.firstFrameTimeout, privacy: .public)s; failing session")
                    self.endDueToNoFirstFrame()
                    return
                }
            }
        }
    }

    /// Shared teardown steps for every liveness-driven ending
    /// (`endDueToLiveness(reason:)` and `endDueToNoFirstFrame()`): guards
    /// `hasStopped` idempotency, appends + persists a diagnostics line,
    /// resumes any in-flight page-load continuation, blanks the page
    /// (`markClosing()` then `closeSession()`, best-effort, same order and
    /// rationale as `stop()`), and removes both script-message handlers.
    /// Does NOT set `state` — callers set the terminal state themselves
    /// (`.ended` vs `.failed`) after this returns.
    ///
    /// - Parameter reason: Appended to `diagnostics` as `terminal reason:
    ///   <reason>`.
    /// - Returns: `true` if teardown ran (the caller should proceed to set
    ///   `state`); `false` if the session had already stopped (the caller
    ///   must NOT touch `state` — this is what prevents a first frame that
    ///   arrives between the verdict and the teardown from resurrecting the
    ///   session, since `recordFrameReceived()` itself also checks
    ///   `hasStopped`, and either guard winning is sufficient).
    @discardableResult
    private func performLivenessTeardown(reason: String) -> Bool {
        guard !hasStopped else { return false }
        hasStopped = true
        cooldownUntil = nil

        diagnostics.append("[\(Self.diagTimestamp())] terminal reason: \(reason)")
        persistDiagnostics()

        pageLoadContinuation?.resume()
        pageLoadContinuation = nil

        Task { [weak webView] in
            guard let webView else { return }
            // markClosing() first — see the identical comment in stop()
            // above.
            _ = try? await webView.callAsyncJavaScript(
                "if (window.markClosing) { window.markClosing(); }",
                contentWorld: .page
            )
            // Bead gateopener-1pm.4: see `stop()`'s identical comment on
            // `Self.teardownJS`.
            _ = try? await webView.callAsyncJavaScript(Self.teardownJS, contentWorld: .page)
        }

        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "diag")

        return true
    }

    /// Common teardown for both stall and hard-timeout endings: runs the
    /// shared teardown steps (`performLivenessTeardown(reason:)`) and
    /// transitions to `.ended` (never `.failed` — the door closing its own
    /// ~28-30s window, or a genuine stall, is a NORMAL end of session, not
    /// an error).
    ///
    /// - Parameter reason: A short, human-readable terminal reason (e.g.
    ///   "stall after 6.0s" or "hard timeout after 35.0s") appended to
    ///   `diagnostics` and persisted before `state` transitions to `.ended`.
    func endDueToLiveness(reason: String) {
        guard performLivenessTeardown(reason: reason) else { return }
        state = .ended
    }

    /// Teardown for the "rtc/offer succeeded but no frame ever arrived"
    /// failure (bead gateopener-41m.8): runs the SAME shared teardown steps
    /// as `endDueToLiveness(reason:)` via `performLivenessTeardown(reason:)`,
    /// but transitions to `.failed("No video from door camera")` instead of
    /// `.ended` — unlike a stall or the hard timeout, a session that never
    /// received a single frame is an error, not a normal end of stream.
    func endDueToNoFirstFrame() {
        guard performLivenessTeardown(reason: "no first frame after \(firstFrameTimeout)s") else { return }
        state = .failed("No video from door camera")
    }

    // MARK: - rtc/offer (Swift-side; the bearer token never reaches page JS)

    private struct OfferResponse: Decodable { let answer: String }

    /// Maps a `URLError` (the request never reached the door at all) to a
    /// `DoorVideoBusyPolicy.OfferOutcome` via `DoorVideoBusyPolicy.classify`
    /// — a pure, `WKWebView`/network-free seam (bead gateopener-41m.9) so
    /// the "500 -> no retry, URLError -> retry" decision can be exercised in
    /// a test without an actual `URLSession` round trip. `internal` (not
    /// `private`) so `@testable import GateOpener` test targets can call it
    /// directly.
    static func classifyTransportFailure(_ urlError: URLError) -> DoorVideoBusyPolicy.OfferOutcome {
        let transportError: DoorVideoBusyPolicy.OfferTransportError = urlError.code == .timedOut ? .timedOut : .other
        return DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: transportError)
    }

    /// Bead gateopener-41m.19 STEP 3 (stale-cache self-heal): whether an
    /// `rtc/offer` PUT's HTTP response status means the endpoint id used for
    /// that PUT is no longer valid and `appSettings.cachedCameraEndpointId`
    /// should be cleared so the NEXT session performs a fresh live discovery
    /// rather than repeatedly retrying a dead cached id.
    ///
    /// `true` ONLY for `404` (endpoint unknown to the door/cloud) and `410`
    /// (endpoint gone — treated identically to 404 per this bead's brief,
    /// since distinguishing them offers no different action). Every other
    /// status — in particular `500` (door busy, a normal transient
    /// condition, NOT a sign the endpoint id is wrong) and any other
    /// 4xx/5xx — returns `false`. Also `false` for a `nil` status (timeouts
    /// and other transport/network failures never reached the door at all,
    /// so they say nothing about whether the endpoint id itself is valid).
    ///
    /// `internal` (not `private`) so `@testable import GateOpener` test
    /// targets can call it directly without exercising a real `URLSession`
    /// round trip.
    static func shouldInvalidateCachedCamera(forHTTPStatus status: Int?) -> Bool {
        switch status {
        case 404, 410:
            return true
        default:
            return false
        }
    }

    /// Builds the `URLRequest` for a single `rtc/offer` PUT attempt — a
    /// pure, `WKWebView`/network-free seam so the request's shape
    /// (method, headers, endpoint percent-encoding, JSON body,
    /// `timeoutInterval`) can be asserted in a test without an actual
    /// `URLSession` round trip. `internal` (not `private`) so `@testable
    /// import GateOpener` test targets can call it directly.
    ///
    /// Returns `nil` on a malformed URL or a JSON-encoding failure of the
    /// body — both unreachable-in-practice programmer-error paths, matching
    /// `putOfferOnce`'s `.network` fallback for either case.
    static func makeOfferRequest(endpointId: String, sessionId: String, offerSDP: String, token: String) -> URLRequest? {
        // '#' -> %23 only, matching the proven recipe (NOT full percent
        // encoding, which the door's signaling backend does not expect).
        let encodedEndpoint = endpointId.replacingOccurrences(of: "#", with: "%23")
        guard let url = URL(string: "\(ComelitAPI.baseURL)/servicerest/devicecom/endpoint/\(encodedEndpoint)/rtc/offer") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = Self.offerTimeout
        request.setValue("bearer \(token)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("ktor-client", forHTTPHeaderField: "user-agent")
        let body: [String: String] = ["sessionId": sessionId, "offer": offerSDP]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }
        request.httpBody = httpBody
        return request
    }

    /// A single `rtc/offer` PUT attempt, classified via
    /// `DoorVideoBusyPolicy.classify(httpStatus:transportError:)` rather than
    /// thrown as a raw HTTP-status/transport `Error` — mirrors macOS's
    /// `DoorVideoSession.putOfferOnce` exactly (including the malformed-URL
    /// fallback to `.network`, an unreachable-in-practice programmer-error
    /// path).
    private func putOfferOnce(
        endpointId: String,
        token: String,
        sdp: String,
        sessionId: String
    ) async -> (outcome: DoorVideoBusyPolicy.OfferOutcome, answer: String?) {
        guard let request = Self.makeOfferRequest(endpointId: endpointId, sessionId: sessionId, offerSDP: sdp, token: token) else {
            return (.network, nil)
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch let urlError as URLError {
            return (Self.classifyTransportFailure(urlError), nil)
        } catch {
            return (DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .other), nil)
        }
        guard let http = response as? HTTPURLResponse else {
            return (DoorVideoBusyPolicy.classify(httpStatus: nil, transportError: .other), nil)
        }
        let outcome = DoorVideoBusyPolicy.classify(httpStatus: http.statusCode, transportError: nil)
        guard outcome == .accepted else {
            return (outcome, nil)
        }
        guard let decoded = try? JSONDecoder().decode(OfferResponse.self, from: data) else {
            // The door said 200 but the body did not decode -- treat as a
            // server-error outcome (distinct from `.doorBusy`/`.accepted`)
            // rather than accepting a session with no usable answer SDP.
            return (.serverError(http.statusCode), nil)
        }
        return (.accepted, decoded.answer)
    }

    /// Issues the `rtc/offer` PUT with the same policy as macOS's
    /// `DoorVideoSession.putOfferWithRetry`: ONE attempt, classified via
    /// `DoorVideoBusyPolicy.classify`. Per that policy's `shouldRetry`, the
    /// ONLY retryable outcome is `.network` — retried exactly ONCE, after
    /// 500ms, with a FRESH `sessionId`. Every other outcome (`.doorBusy`,
    /// `.unauthorized`, `.serverError`, `.timedOut`) is NOT retried and
    /// thrown immediately as `DoorVideoSessionError.offer(outcome)` so
    /// `start()` can map the SPECIFIC outcome via
    /// `DoorVideoBusyPolicy.failureMessage(for:)`.
    ///
    /// The SAME offer SDP is reused across the one allowed retry
    /// (deliberately NOT regenerated) — see macOS's doc comment on the same
    /// method for why.
    ///
    /// On `.accepted`, records `registry.recordSessionAccepted(at:)` and
    /// sets `offerAccepted = true` (consulted at every terminal transition
    /// via `DoorVideoSessionRegistry.shouldRecordEnd(offerAccepted:)`)
    /// before returning the answer SDP.
    ///
    /// Bead gateopener-1pm.8: a `.doorBusy` answer to an offer sent after the
    /// short (client-close) cooldown is not thrown; instead this waits out
    /// the full cooldown and sends ONE more PUT (no further retries). A
    /// `stop()` or newer `start()` during that wait or PUT throws
    /// `CancellationError`.
    ///
    /// Every `await` in this func is followed by a `hasStopped` check before
    /// any further diagnostics/registry side effect, so a `stop()` racing an
    /// in-flight PUT or the retry's sleep cannot record a diag line or
    /// registry mutation after the session has been torn down.
    ///
    /// `internal` so tests can drive it with a stubbed `urlSession`.
    func putOfferWithRetry(endpointId: String, token: String, sdp: String, attempt generationToken: UInt64) async throws -> String {
        let maxAttempts = 2 // one attempt + at most one .network retry

        for attempt in 1...maxAttempts {
            guard isCurrent(generationToken) else { throw DoorVideoSessionError.offer(.network) }

            let sessionId = UUID().uuidString.lowercased()
            let attemptStart = Date()
            let fullCooldownDeadline = registry.fullCooldownDeadlineIfShort(now: attemptStart)
            let (outcome, answer) = await putOfferOnce(endpointId: endpointId, token: token, sdp: sdp, sessionId: sessionId)
            let latencyMs = Int(Date().timeIntervalSince(attemptStart) * 1000)

            guard isCurrent(generationToken) else { throw DoorVideoSessionError.offer(.network) }

            if outcome == .accepted, let answer {
                Self.logger.notice("rtc/offer attempt \(attempt, privacy: .public)/\(maxAttempts, privacy: .public) succeeded")
                diagnostics.append("[\(Self.diagTimestamp())] rtc/offer attempt \(attempt)/\(maxAttempts) status=200 latencyMs=\(latencyMs)")
                offerAccepted = true
                registry.recordSessionAccepted(at: Date())
                return answer
            }

            let retryable = DoorVideoBusyPolicy.shouldRetry(outcome)
            Self.logger.notice("rtc/offer attempt \(attempt, privacy: .public)/\(maxAttempts, privacy: .public) failed: \(String(describing: outcome), privacy: .public), retryable=\(retryable, privacy: .public)")

            let statusDescription = Self.statusDescription(for: outcome)
            diagnostics.append("[\(Self.diagTimestamp())] rtc/offer attempt \(attempt)/\(maxAttempts) status=\(statusDescription) latencyMs=\(latencyMs) retryable=\(retryable)")

            guard isCurrent(generationToken) else { throw DoorVideoSessionError.offer(outcome) }

            if let wait = registry.retryWaitIfShortCooldownRefused(outcome: outcome, fullCooldownDeadline: fullCooldownDeadline) {
                let line = VideoDiagnosticsStage.shortCooldownRefused(seconds: Self.seconds(wait))
                Self.logger.notice("\(line, privacy: .public)")
                diagnostics.append("[\(Self.diagTimestamp())] \(line)")
                await sleepShowingCooldown(wait, attempt: generationToken)
                guard isCurrent(generationToken) else { throw CancellationError() }
                return try await putOfferAfterFullCooldown(endpointId: endpointId, token: token, sdp: sdp, attempt: generationToken)
            }

            guard retryable, attempt < maxAttempts else {
                throw DoorVideoSessionError.offer(outcome)
            }

            try? await Task.sleep(for: .milliseconds(500))
            guard isCurrent(generationToken) else { throw DoorVideoSessionError.offer(outcome) }
        }
        // Unreachable: the loop above always either returns or throws on
        // its final iteration.
        throw DoorVideoSessionError.offer(.network)
    }

    /// The single PUT that follows a refused short cooldown.
    private func putOfferAfterFullCooldown(endpointId: String, token: String, sdp: String, attempt generationToken: UInt64) async throws -> String {
        let attemptStart = Date()
        let (outcome, answer) = await putOfferOnce(endpointId: endpointId, token: token, sdp: sdp, sessionId: UUID().uuidString.lowercased())
        let latencyMs = Int(Date().timeIntervalSince(attemptStart) * 1000)

        guard isCurrent(generationToken) else { throw CancellationError() }

        let status = outcome == .accepted ? "200" : Self.statusDescription(for: outcome)
        diagnostics.append("[\(Self.diagTimestamp())] rtc/offer attempt after full cooldown status=\(status) latencyMs=\(latencyMs)")
        guard outcome == .accepted, let answer else {
            throw DoorVideoSessionError.offer(outcome)
        }
        offerAccepted = true
        registry.recordSessionAccepted(at: Date())
        return answer
    }

    private static func statusDescription(for outcome: DoorVideoBusyPolicy.OfferOutcome) -> String {
        let diagLabel = DoorVideoBusyPolicy.diagLabel(for: outcome)
        switch outcome {
        case .doorBusy:
            return "500 \(diagLabel)"
        case .serverError(let status):
            return "\(status) \(diagLabel)"
        case .unauthorized, .timedOut, .network, .accepted, .noReflexiveCandidate:
            // `.noReflexiveCandidate`'s label already carries the "500".
            return diagLabel
        }
    }

    // MARK: - Diagnostics (bead gateopener-672.27)

    /// A monotonic-enough, human-readable timestamp for `diagnostics` lines:
    /// milliseconds since epoch, matching the format `door-video.html`'s own
    /// `diag()` helper uses for its page-side lines, so Swift- and page-
    /// originated lines in the merged log sort/compare consistently.
    private static func diagTimestamp() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    /// One-shot snapshot of the current network path via a short-lived
    /// `NWPathMonitor`, for the "session start" diagnostics line. Never logs
    /// anything more specific than interface types and IPv4/IPv6/expensive
    /// support -- no addresses. `NWPathMonitor` only delivers its first path
    /// asynchronously (there is no synchronous "current path" API without
    /// starting one), so this `await`s its first delivery (or a short
    /// timeout, via a `race` against `Task.sleep`, so a session can never
    /// hang waiting on this) rather than blocking any thread synchronously
    /// -- `start()` is `@MainActor`, and a blocking wait here would freeze
    /// the whole app's UI for up to the timeout on every session start.
    private static func currentNetworkPathDescription() async -> String {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
                    let monitor = NWPathMonitor()
                    let queue = DispatchQueue(label: "ie.boboco.GateOpener.video.diag.pathmonitor")
                    monitor.pathUpdateHandler = { path in
                        let interfaceTypes = path.availableInterfaces.map { "\($0.type)" }
                        let description = "interfaces=\(interfaceTypes) ipv4=\(path.supportsIPv4) ipv6=\(path.supportsIPv6) expensive=\(path.isExpensive)"
                        monitor.cancel()
                        continuation.resume(returning: description)
                    }
                    monitor.start(queue: queue)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                return "unknown"
            }
            // First finisher wins; cancel the other (the timeout task if the
            // path arrived first, or -- harmlessly, since the continuation
            // is one-shot and NWPathMonitor.cancel() is idempotent -- the
            // monitor task if the timeout fired first).
            guard let first = await group.next() ?? nil else { return "unknown" }
            group.cancelAll()
            return first
        }
    }

    /// Persists `diagnostics.text` to the app-group shared defaults (falling
    /// back to `.standard` if the App Group entitlement is unavailable, e.g.
    /// a plain SPM test target with no entitlements at all -- see
    /// `SharedContainer.sharedDefaults()`'s doc comment), so a Release
    /// (TestFlight) build still leaves a shareable log after every session,
    /// not just failures.
    private func persistDiagnostics() {
        diagnostics.persist(to: SharedContainer.sharedDefaults() ?? .standard)
    }

    /// Called (on the main actor) by `DiagScriptMessageForwarder` on every
    /// "diag" message from `door-video.html`'s `diag()` helper -- see that
    /// type's doc comment. Appends the page's own already-timestamped line
    /// verbatim (it is prefixed with `[<page-side-ms>]` by the page itself,
    /// distinguishable from this file's Swift-side lines only by the
    /// magnitude of the timestamp if ever compared -- both are epoch-ish
    /// millisecond counters).
    fileprivate func recordDiagMessage(_ line: String) {
        guard !hasStopped else { return }
        diagnostics.append("[page] \(line)")
    }
}

// MARK: - AudioSessionControlling (bead gateopener-1pm.4)

/// Seam behind every real `AVAudioSession` category/active-state mutation
/// `DoorVideoSession` makes, so a test can verify the DECISION (which plan,
/// when, how many times) without ever touching the real audio session. Not
/// `@MainActor`-isolated: `DoorVideoSession` itself is `@MainActor` and
/// every conformer is only ever driven from that isolation, so no
/// cross-actor call ever occurs in practice.
public protocol AudioSessionControlling {
    func apply(_ plan: DoorVideoSession.AudioSessionPlan) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

/// The real, production `AudioSessionControlling` — a thin wrapper around
/// `AVAudioSession.sharedInstance()`. The default for every real
/// `DoorVideoSession.init` call site.
public struct RealAudioSessionController: AudioSessionControlling {
    public init() {}

    public func apply(_ plan: DoorVideoSession.AudioSessionPlan) throws {
        try AVAudioSession.sharedInstance().setCategory(plan.category, mode: plan.mode, options: plan.options)
    }

    public func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        try AVAudioSession.sharedInstance().setActive(active, options: options)
    }
}

#if DEBUG
extension DoorVideoSession {
    /// Builds a `DoorVideoSession` that never touches the network or loads
    /// `door-video.html`: `start()` instead runs a canned
    /// `.connecting` -> `.streaming` -> `.ended` timeline, driven purely by
    /// `Task.sleep`. Used by `--mock-video` (`DebugLaunchOptions`) so the
    /// door-video panel (bead gateopener-672.12) can be exercised on the
    /// simulator, where `--mock-gate`'s `cachedGates` has no camera
    /// endpoint and a real `DoorVideoSession` would fail fast with "No
    /// camera".
    ///
    /// The real dependencies (`tokenManager`, `gateClient`, `appSettings`)
    /// are still required by `init` but are never exercised by the stub
    /// timeline, so throwaway-but-real instances are constructed here
    /// rather than widening `init`'s parameters to optionals for a
    /// DEBUG-only path.
    ///
    /// - Parameters:
    ///   - connectingDelay: How long `state` stays `.connecting` before
    ///     flipping to `.streaming` (or, when `failAfter` is non-`nil`, to
    ///     `.failed`). Defaults to 2s.
    ///   - streamingDuration: How long `state` stays `.streaming` before
    ///     flipping to `.ended`. Defaults to 8s. Ignored when `failAfter` is
    ///     non-`nil`, since that timeline never reaches `.streaming`.
    ///   - failAfter: When non-`nil` (bead gateopener-41m.14, for testing
    ///     `DoorVideoPinPolicy`-driven renewal on a `.failed` outcome), the
    ///     stub finishes as `.failed(failAfter)` after `connectingDelay`
    ///     instead of ever reaching `.streaming`. `nil` (the default) runs
    ///     the normal `.connecting` -> `.streaming` -> `.ended` timeline.
    ///   - failBeforeActivation: When non-`nil` (bead gateopener-1pm.4 FIX,
    ///     reviewer-flagged gap), simulates a `.call` session failing
    ///     BEFORE `activateCallAudioSession()` ever runs — e.g. the real
    ///     `start(mode:)` denied-mic-preflight path, which fails before
    ///     `.connecting` is even entered. Takes priority over `failAfter`/
    ///     `connectingDelay`/`streamingDuration` (none of which apply once
    ///     this is set). `nil` (the default) leaves this behavior out
    ///     entirely.
    ///   - registry: The `DoorVideoSessionRegistry` this stub is constructed
    ///     with. Defaults to a FRESH, isolated instance (NOT `.shared`) —
    ///     bead gateopener-41m.9's edge case: `debugStub` must not consult
    ///     the process-wide registry unless a caller opts in explicitly by
    ///     passing one (e.g. a test asserting registry interaction), since
    ///     other tests rely on `debugStub`'s instant, side-effect-free
    ///     starts and must not have their timing perturbed by a busy-cooldown
    ///     left behind by an unrelated real session. In practice this stub's
    ///     canned timeline never calls into the registry either way (it never
    ///     reaches `putOfferWithRetry` or the terminal-state registry hook's
    ///     `offerAccepted` check, which is always `false` here) — the fresh
    ///     instance is defensive/documentation-of-intent rather than
    ///     load-bearing today.
    ///   - mode: Bead gateopener-1pm.4: pre-sets `session.mode` (bypassing
    ///     `start(mode:)`'s own argument-based assignment — see that
    ///     method's doc comment on why the debug-stub early-return happens
    ///     BEFORE `self.mode = mode` is assigned there) so a coordinator
    ///     test can drive a `.call` stub via a plain `session.start()`, the
    ///     same call a real `.call` session's caller would make. Defaults
    ///     to `.view`, matching every stub call site before this bead.
    ///   - audioSessionController: Defaults to a FRESH `NoOpAudioSessionController`
    ///     (NOT the production `RealAudioSessionController`) — the same
    ///     divergence-from-production-default pattern as `registry` above:
    ///     a `.call` stub run inside a test target must NEVER actually
    ///     activate `.playAndRecord` on whatever machine/simulator is
    ///     running the test suite.
    public static func debugStub(
        connectingDelay: TimeInterval = 2,
        streamingDuration: TimeInterval = 8,
        failAfter: String? = nil,
        failBeforeActivation: String? = nil,
        registry: DoorVideoSessionRegistry = DoorVideoSessionRegistry(),
        mode: Mode = .view,
        audioSessionController: AudioSessionControlling = NoOpAudioSessionController()
    ) -> DoorVideoSession {
        let session = DoorVideoSession(
            tokenManager: TokenManager(api: ComelitAPI(), credentialStore: DebugStubNullCredentialStore()),
            gateClient: DebugStubNullGateOpening(),
            appSettings: AppSettings(defaults: UserDefaults(suiteName: "ie.boboco.GateOpener.debugStub") ?? .standard),
            registry: registry,
            audioSessionController: audioSessionController
        )
        session.mode = mode
        session.debugStubTimeline = (
            connectingDelay: connectingDelay,
            streamingDuration: streamingDuration,
            failAfter: failAfter,
            failBeforeActivation: failBeforeActivation
        )
        return session
    }

    /// TEST-ONLY hook (bead gateopener-1pm.4 FIX, reviewer-flagged gap): lets
    /// a test force a SECOND terminal `state` transition directly (e.g.
    /// `.ended` -> `.failed(...)`), reproducing the race where `stop()`
    /// lands during `startNegotiation()`'s pending `await` and that await's
    /// eventual throw then lands in a `.failed(...)` catch — without
    /// needing a real WKWebView/negotiation pipeline to drive that race.
    /// `internal` (not `private`) so `@testable import GateOpener` test
    /// targets can call it; `#if DEBUG`-gated like the rest of this
    /// extension, so it never ships in a release build.
    func forceStateForTesting(_ newState: State) {
        state = newState
    }

    /// TEST-ONLY: loads `html` as if it were `door-video.html`, so a test can
    /// exercise `stop()`'s page close without network or a real peer.
    func loadPageForTesting(_ html: String) async throws {
        webView.loadHTMLString(html, baseURL: nil)
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if let ready = try? await webView.callAsyncJavaScript(
                "return window.__ready === true;", contentWorld: .page
            ) as? Bool, ready {
                pageLoaded = true
                return
            }
        }
        throw DoorVideoSessionError.negotiationFailed
    }

    /// Runs the canned timeline installed by `debugStub`. Never touches
    /// `webView`/network/JS bridging — `state` transitions are the only
    /// observable effect, matching what `DoorVideoView` needs to render the
    /// "Connecting…" overlay and then the (blank, since no real page is
    /// loaded) streaming state.
    ///
    /// Bead gateopener-1pm.4: `activateCallAudioSession()` is called right
    /// after entering `.connecting`, mirroring where a REAL `.call` session
    /// activates its audio session (before negotiation, which the stub has
    /// no equivalent of) — a no-op for `.view` per that method's own guard.
    /// `restoreAmbientAudioSessionIfNeeded()` needs NO explicit call here:
    /// every terminal `state =` assignment below runs through `state.
    /// didSet`, which already calls it (see that `case`'s doc comment).
    ///
    /// FIX (reviewer-flagged gap): `timeline.failBeforeActivation`, when
    /// set, fails straight from `.idle` to `.failed(...)` and returns
    /// BEFORE `state = .connecting`/`activateCallAudioSession()` ever run
    /// — mirroring the real `start(mode:)` denied-mic-preflight path,
    /// which fails before entering `.connecting` too.
    fileprivate func runDebugStubTimeline(
        _ timeline: (
            connectingDelay: TimeInterval,
            streamingDuration: TimeInterval,
            failAfter: String?,
            failBeforeActivation: String?
        ),
        attempt: UInt64
    ) async {
        if let failureMessage = timeline.failBeforeActivation {
            hasStopped = true
            state = .failed(failureMessage)
            return
        }

        state = .connecting
        activateCallAudioSession()
        try? await Task.sleep(for: .seconds(timeline.connectingDelay))
        guard isCurrent(attempt) else { return }

        if let failureMessage = timeline.failAfter {
            hasStopped = true
            state = .failed(failureMessage)
            return
        }

        state = .streaming
        try? await Task.sleep(for: .seconds(timeline.streamingDuration))
        guard isCurrent(attempt) else { return }

        hasStopped = true
        state = .ended
    }
}

/// Bead gateopener-1pm.4: records every `AudioSessionControlling` call
/// without ever touching the real `AVAudioSession` — the default
/// `audioSessionController` for `debugStub` above (never the production
/// `RealAudioSessionController`), and directly constructible by a test
/// that wants to assert on `appliedPlans`/`activeCalls` itself.
public final class NoOpAudioSessionController: AudioSessionControlling {
    public private(set) var appliedPlans: [DoorVideoSession.AudioSessionPlan] = []
    public private(set) var activeCalls: [(active: Bool, options: AVAudioSession.SetActiveOptions)] = []

    public init() {}

    public func apply(_ plan: DoorVideoSession.AudioSessionPlan) throws {
        appliedPlans.append(plan)
    }

    public func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        activeCalls.append((active, options))
    }
}

/// Throwaway `CredentialStoring` used only by `debugStub` — never actually
/// called, since the stub timeline never resolves a token.
private struct DebugStubNullCredentialStore: CredentialStoring {
    func saveCredentials(username: String, password: String) throws {}
    func loadCredentials() throws -> (username: String, password: String)? { nil }
    func deleteCredentials() throws {}
    func saveTokens(_ tokens: TokenSet) throws {}
    func loadTokens() throws -> TokenSet? { nil }
    func deleteTokens() throws {}
}

/// Throwaway `GateOpening` used only by `debugStub` — never actually called,
/// since the stub timeline never discovers or opens anything.
private struct DebugStubNullGateOpening: GateOpening {
    func discover(aptId: String?) async throws -> [Endpoint] { [] }
    func open(endpointId: String) async throws {}
}
#endif

// MARK: - Errors

enum DoorVideoSessionError: Error, Equatable {
    case cameraNotFound
    case negotiationFailed
    /// Wraps a classified `rtc/offer` failure outcome so callers (`start()`)
    /// can distinguish `.doorBusy`/`.unauthorized`/`.timedOut`/`.network`/
    /// `.serverError` and map each to its own `DoorVideoSession.State.failed`
    /// message via `DoorVideoBusyPolicy.failureMessage(for:)`. Mirrors
    /// macOS's `DoorVideoSessionError.offer` exactly.
    case offer(DoorVideoBusyPolicy.OfferOutcome)
}

// MARK: - WKNavigationDelegate

extension DoorVideoSession: WKNavigationDelegate {
    public nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.pageLoadContinuation?.resume()
            self.pageLoadContinuation = nil
        }
    }

    public nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.pageLoadContinuation?.resume()
            self.pageLoadContinuation = nil
        }
    }

    public nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.pageLoadContinuation?.resume()
            self.pageLoadContinuation = nil
        }
    }
}

// MARK: - WKUIDelegate (mic permission grant, bead gateopener-1pm.1)

extension DoorVideoSession: WKUIDelegate {
    /// Answers WKWebView's mic/camera permission prompt for `door-
    /// video.html`'s page. Kept as a thin wrapper around the two pure
    /// statics below (`mediaCaptureDecision`/`isOurOrigin`) so the actual
    /// decision logic is unit-testable without a real `WKSecurityOrigin`/
    /// `WKUIDelegate` call.
    ///
    /// Deliberately NOT `nonisolated` (unlike `WKNavigationDelegate` above):
    /// `WKSecurityOrigin.protocol`/`.host` are themselves `@MainActor`-
    /// isolated in the SDK's overlay, so reading them requires this method
    /// to run on the main actor too — which it already does, since
    /// `DoorVideoSession` itself is `@MainActor` and this delegate is only
    /// ever installed on `webView` (also main-actor-confined). `type` and
    /// `mediaCaptureDecision`/`isOurOrigin` are pure/`nonisolated`, so no
    /// hop is otherwise needed; `decisionHandler` is invoked synchronously.
    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        let originIsOurs = Self.isOurOrigin(protocol: origin.protocol, host: origin.host)
        decisionHandler(Self.mediaCaptureDecision(type: type, originIsOurs: originIsOurs))
    }

    /// Pure decision behind the delegate method above: grants ONLY a
    /// microphone request from our own page's origin. A VIEW-only session
    /// (the only kind that exists today) never calls `getUserMedia` at
    /// all, so in practice this only ever fires once bead 1pm.4/1pm.5's
    /// CALL mode lands (or the DEBUG-only mic probe, bead 1pm.1, runs).
    /// Camera is never requested by this app and is denied unconditionally
    /// (`.cameraAndMicrophone` is also denied — it is not "microphone
    /// only", so it fails the `type == .microphone` check below). A
    /// microphone request from any origin OTHER than our own page is
    /// denied too — `door-video.html` never loads third-party content, so
    /// there should never legitimately be one — per this bead's HARD RULE
    /// that view-only sessions must never request the mic and no
    /// cross-origin content may ever acquire it.
    nonisolated static func mediaCaptureDecision(type: WKMediaCaptureType, originIsOurs: Bool) -> WKPermissionDecision {
        guard originIsOurs, type == .microphone else { return .deny }
        return .grant
    }

    /// Pure origin check behind `mediaCaptureDecision`'s `originIsOurs`
    /// argument, taking plain strings (rather than a real
    /// `WKSecurityOrigin`, which cannot be constructed directly in a test)
    /// so it is independently testable.
    ///
    /// `door-video.html` is loaded via `loadFileURL` today, i.e. a
    /// `file://` origin — `WKSecurityOrigin` reports `protocol == "file"`
    /// and an EMPTY `host` for that scheme, so `host` is deliberately
    /// unchecked here (any host, including empty, is accepted for the
    /// `file` protocol).
    ///
    /// Bead gateopener-1pm.2 may move `door-video.html` to a secure-context
    /// origin (an https baseURL or a `localhost` origin) for
    /// `getUserMedia` to be reliably exposed at all. NOT implemented here
    /// — this bead is scoped to the file:// spike only — but if/when 1pm.2
    /// lands, this function must be widened to also accept that specific
    /// new origin BY EXACT HOST (never "any https host"), or a malicious
    /// page loaded some other way could otherwise pass this check.
    nonisolated static func isOurOrigin(protocol originProtocol: String, host: String) -> Bool {
        originProtocol == "file"
    }
}

// MARK: - "frame" liveness channel

/// Receives "frame" messages on behalf of a `DoorVideoSession` without the
/// session itself being retained by `WKUserContentController` (see
/// `DoorVideoSession.init`'s doc comment on why `add(_:name:)` is never
/// given `self` directly).
private final class ScriptMessageForwarder: NSObject, WKScriptMessageHandler {
    private weak var target: DoorVideoSession?

    init(target: DoorVideoSession) {
        self.target = target
    }

    /// Receives a "frame" message every time the page's
    /// `requestVideoFrameCallback` loop posts one (throttled to ~2Hz in
    /// `door-video.html`). Records `Date()` (the Swift-side receipt time,
    /// not the page's `now` timestamp — the two clocks are not directly
    /// comparable and only the RELATIVE gap between successive Swift-side
    /// receipts matters for stall detection) and, on the first frame,
    /// transitions `.connecting` -> `.streaming`.
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "frame" else { return }
        Task { @MainActor [weak target] in
            target?.recordFrameReceived()
        }
    }
}

extension DoorVideoSession {
    /// Called (on the main actor) by `ScriptMessageForwarder` on every
    /// "frame" message; see that type's doc comment. Internal surface only
    /// so the forwarder can drive it despite `lastFrameAt`/`state`/
    /// `hasStopped` being otherwise private. No-ops once the session has
    /// stopped (mirrors every other post-`stop()` guard in this file).
    fileprivate func recordFrameReceived() {
        guard !hasStopped else { return }
        lastFrameAt = Date()
        if state == .connecting {
            state = .streaming
        }
    }
}

// MARK: - "diag" diagnostics channel (bead gateopener-672.27)

/// Receives "diag" messages on behalf of a `DoorVideoSession`, mirroring
/// `ScriptMessageForwarder` above exactly (same weak-referencing shim
/// rationale — see `DoorVideoSession.init`'s doc comment). A second,
/// separate forwarder type (rather than making `ScriptMessageForwarder`
/// handle multiple names) so each message name's routing stays a trivial,
/// obviously-correct one-liner.
private final class DiagScriptMessageForwarder: NSObject, WKScriptMessageHandler {
    private weak var target: DoorVideoSession?

    init(target: DoorVideoSession) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "diag", let line = message.body as? String else { return }
        Task { @MainActor [weak target] in
            target?.recordDiagMessage(line)
        }
    }
}
