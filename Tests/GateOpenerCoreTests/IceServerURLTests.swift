import Foundation
import Testing
@testable import GateOpenerCore

/// Tests for `IceServerList.urls(host:port:resolved:)` (bead
/// gateopener-672.28, moved to Core in gateopener-6s8.5): the pure
/// formatting/ordering function that builds the `stun:` URL list injected
/// into `window.__ICE_SERVERS__`.
///
/// Root cause under test: on an IPv6-only/NAT64 cellular network, a bare
/// IPv4 STUN literal gives WKWebView's ICE gathering no usable route, while
/// an IPv6 (possibly NAT64-synthesized) literal or the hostname form
/// (WebKit resolves it itself, including NAT64 synthesis) does. This suite
/// locks down that IPv6 entries are included, bracketed, and ordered before
/// IPv4 entries, with the hostname form always first and never dropped, and
/// that the Google STUN fallback servers (`IceServerList.extraStunURLs`)
/// are always appended last, exactly once.
struct IceServerURLTests {
    private let host = "stun.cloud.comelitgroup.com"
    private let port = 3478

    // MARK: - Hostname first

    /// MUTATION CHECK: removing the unconditional `"stun:\(host):\(port)"`
    /// seed entry in `IceServerList.urls` (Sources/GateOpenerCore/
    /// IceServerList.swift) makes this fail — the first element would
    /// instead be an IP literal (or the array would be empty when
    /// `resolved` is empty).
    @Test func hostnameFormIsAlwaysFirst() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET6, address: "2001:db8::1"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)
        #expect(urls.first == "stun:\(host):\(port)")
    }

    // MARK: - IPv6 bracketed, IPv4 unbracketed and last

    /// MUTATION CHECK: swapping the IPv6/IPv4 loop order in
    /// `IceServerList.urls` (iterating `AF_INET` before `AF_INET6`) makes
    /// `urls[1]` the IPv4 entry and `urls[2]` the IPv6 entry, failing these
    /// exact-index assertions.
    ///
    /// MUTATION CHECK: dropping the `[` `]` brackets around the IPv6
    /// address (formatting it as `"stun:\(addr):\(port)"` instead of
    /// `"stun:[\(addr)]:\(port)"`) makes the bracket-format assertion fail.
    @Test func ipv6IsBracketedAndOrderedBeforeUnbracketedIPv4() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET6, address: "2001:db8::1"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)

        #expect(urls.count == 3 + IceServerList.extraStunURLs.count)
        #expect(urls[1] == "stun:[2001:db8::1]:\(port)")
        #expect(urls[2] == "stun:1.2.3.4:\(port)")

        // Explicit bracket-format checks, independent of index.
        #expect(urls.contains("stun:[2001:db8::1]:\(port)"))
        #expect(!urls.contains("stun:2001:db8::1:\(port)"))
    }

    /// Resolver order within a family is preserved (not sorted): two IPv6
    /// addresses and two IPv4 addresses keep their relative order from
    /// `resolved`.
    ///
    /// MUTATION CHECK: sorting or reversing entries within a family (e.g.
    /// alphabetically) instead of preserving resolver order flips the
    /// expected index-2/3 and index-4/5 pairs below.
    @Test func resolverOrderIsPreservedWithinEachFamily() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "10.0.0.1"),
            (family: AF_INET6, address: "2001:db8::1"),
            (family: AF_INET, address: "10.0.0.2"),
            (family: AF_INET6, address: "2001:db8::2"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)

        #expect(urls == [
            "stun:\(host):\(port)",
            "stun:[2001:db8::1]:\(port)",
            "stun:[2001:db8::2]:\(port)",
            "stun:10.0.0.1:\(port)",
            "stun:10.0.0.2:\(port)",
        ] + IceServerList.extraStunURLs)
    }

    // MARK: - Dedupe

    /// MUTATION CHECK: removing the `if !urls.contains(url)` dedupe guards
    /// in `IceServerList.urls` makes this fail — `urls.count` would be
    /// larger than expected, with the repeated IPv4/IPv6 addresses each
    /// appearing twice.
    @Test func repeatedAddressesAreDeduped() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET6, address: "2001:db8::1"),
            (family: AF_INET6, address: "2001:db8::1"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)

        #expect(urls.count == 3 + IceServerList.extraStunURLs.count)
        #expect(urls == [
            "stun:\(host):\(port)",
            "stun:[2001:db8::1]:\(port)",
            "stun:1.2.3.4:\(port)",
        ] + IceServerList.extraStunURLs)
    }

    // MARK: - Empty resolved list

    /// MUTATION CHECK: any code path that returns `[]` instead of the
    /// unconditional hostname entry when `resolved` is empty (e.g. an
    /// early `guard !resolved.isEmpty else { return [] }`) makes this
    /// fail.
    @Test func emptyResolvedListYieldsJustTheHostnameEntryPlusExtras() {
        let urls = IceServerList.urls(host: host, port: port, resolved: [])
        #expect(urls == ["stun:\(host):\(port)"] + IceServerList.extraStunURLs)
    }

    // MARK: - Extra (Google) STUN servers

    /// MUTATION CHECK: appending `extraStunURLs` BEFORE the Comelit
    /// hostname/literal entries instead of after (e.g. seeding `urls` with
    /// `extraStunURLs` first in `IceServerList.urls`) makes this fail —
    /// the Comelit hostname entry would no longer be the last-observed
    /// index before the extras run, and the suffix-slice would stop
    /// matching `extraStunURLs` in order.
    @Test func extraStunURLsAreLastAndPresentExactlyOnce() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET6, address: "2001:db8::1"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)

        let extrasCount = IceServerList.extraStunURLs.count
        #expect(extrasCount > 0)
        let suffix = Array(urls.suffix(extrasCount))
        #expect(suffix == IceServerList.extraStunURLs)

        for extra in IceServerList.extraStunURLs {
            #expect(urls.filter { $0 == extra }.count == 1)
        }
    }

    /// MUTATION CHECK: any change that lets a Comelit hostname/literal
    /// entry appear AFTER the extra STUN servers (e.g. appending a
    /// resolved address after the `extraStunURLs` loop in
    /// `IceServerList.urls`) makes this fail.
    @Test func comelitEntriesNeverAppearAfterExtraStunURLs() {
        let resolved: [(family: Int32, address: String)] = [
            (family: AF_INET, address: "1.2.3.4"),
            (family: AF_INET6, address: "2001:db8::1"),
        ]
        let urls = IceServerList.urls(host: host, port: port, resolved: resolved)

        let extrasCount = IceServerList.extraStunURLs.count
        guard let firstExtraIndex = urls.firstIndex(of: IceServerList.extraStunURLs[0]) else {
            Issue.record("expected first extra STUN URL to be present")
            return
        }
        #expect(firstExtraIndex == urls.count - extrasCount)

        let tail = urls[firstExtraIndex...]
        let comelitURLs: Set<String> = [
            "stun:\(host):\(port)",
            "stun:[2001:db8::1]:\(port)",
            "stun:1.2.3.4:\(port)",
        ]
        #expect(tail.allSatisfy { !comelitURLs.contains($0) })
    }
}

// MARK: - Async time-bounded resolver (bead gateopener-nq7)

struct IceServerAsyncResolveTests {
    private final class Gate: @unchecked Sendable {
        private let sem = DispatchSemaphore(value: 0)
        func wait(timeout: TimeInterval) { _ = sem.wait(timeout: .now() + timeout) }
        func open() { sem.signal() }
    }

    private let fake: [(family: Int32, address: String)] = [(family: AF_INET, address: "1.2.3.4")]

    @Test func blockedResolverTimesOutWithEmptyResultPromptly() async {
        let gate = Gate()
        defer { gate.open() }
        let start = Date()
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 0.2) { _ in
            gate.wait(timeout: 30)
            return [(family: AF_INET, address: "9.9.9.9")]
        }
        // Empty proves the 0.2s timeout won over the blocked resolver.
        #expect(result.isEmpty)
        // Protects against a far-too-late timeout (resolver gives up at 30s);
        // the margin absorbs timer and resume delay on a loaded machine.
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func fastResolverResultReturnedUnchanged() async {
        let expected = fake
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 5) { _ in expected }
        #expect(result.count == 1)
        #expect(result.first?.family == AF_INET)
        #expect(result.first?.address == "1.2.3.4")
    }

    @Test @MainActor func blockedResolverDoesNotBlockMainActor() async {
        let gate = Gate()
        defer { gate.open() }
        var mainActorProgressed = false
        let ticker = Task { @MainActor in
            mainActorProgressed = true
            gate.open()
        }
        // The resolver blocks until the main-actor ticker releases it, so
        // resolving cannot finish first unless the main actor is blocked (then
        // the gate gives up after 20s, inside the 60s resolve timeout). No
        // timing race either way.
        _ = await IceServerList.resolveStunAddresses(host: "h", timeout: 60) { _ in
            gate.wait(timeout: 20)
            return []
        }
        #expect(mainActorProgressed)
        await ticker.value
    }

    @Test func emptyResolutionStillYieldsHostnameEntry() {
        let urls = IceServerList.urls(host: "stun.cloud.comelitgroup.com", port: 3478, resolved: [])
        #expect(urls.first == "stun:stun.cloud.comelitgroup.com:3478")
    }
}
