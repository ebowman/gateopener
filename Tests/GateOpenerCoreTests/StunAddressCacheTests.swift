import Foundation
import Testing
#if canImport(Darwin)
import Darwin
#endif
@testable import GateOpenerCore

/// Tests for `StunAddressCache` and the cache-backed
/// `IceServerList.resolveStunAddresses` (bead gateopener-4lb.3).

private func makeDefaults() -> UserDefaults {
    let suite = "StunAddressCacheTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

private func flat(_ addresses: [(family: Int32, address: String)]) -> [String] {
    addresses.map { "\($0.family) \($0.address)" }
}

private let old: [(family: Int32, address: String)] = [(family: AF_INET, address: "1.2.3.4")]
private let new: [(family: Int32, address: String)] = [
    (family: AF_INET6, address: "2001:db8::1"),
    (family: AF_INET, address: "5.6.7.8"),
]

struct StunAddressCacheTests {
    @Test func roundTrip() {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(new, host: "h")
        #expect(flat(cache.load(host: "h")) == flat(new))
    }

    @Test func missingIsEmpty() {
        #expect(StunAddressCache(defaults: makeDefaults()).load(host: "h").isEmpty)
    }

    @Test func emptySaveKeepsExisting() {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "h")
        cache.save([], host: "h")
        #expect(flat(cache.load(host: "h")) == flat(old))
    }

    @Test func malformedDataIsEmpty() {
        let defaults = makeDefaults()
        let cache = StunAddressCache(defaults: defaults)
        let now = Date()
        let malformed: [Any] = [
            "junk",
            42,
            ["a", "b"],
            ["addresses": [[2, "1.2.3.4"]]],
            ["savedAt": "yesterday", "addresses": [[2, "1.2.3.4"]]],
            ["savedAt": now],
            ["savedAt": now, "addresses": "1.2.3.4"],
            ["savedAt": now, "addresses": ["1.2.3.4"]],
            ["savedAt": now, "addresses": [[2]]],
            ["savedAt": now, "addresses": [["2", "1.2.3.4"]]],
            ["savedAt": now, "addresses": [[2, 7]]],
            ["savedAt": now, "addresses": [[2, ""]]],
            ["savedAt": now, "addresses": [[Int.max, "1.2.3.4"]]],
        ]
        for value in malformed {
            defaults.set(value, forKey: "stunAddressCache.h")
            #expect(cache.load(host: "h", now: now).isEmpty, "\(value)")
        }
    }

    @Test func expiryBoundary() {
        let cache = StunAddressCache(defaults: makeDefaults())
        let saved = Date(timeIntervalSinceReferenceDate: 800_000_000)
        cache.save(old, host: "h", now: saved)
        let limit = saved.addingTimeInterval(30 * 24 * 60 * 60)
        #expect(flat(cache.load(host: "h", now: limit)) == flat(old))
        #expect(cache.load(host: "h", now: limit.addingTimeInterval(1)).isEmpty)
    }

    @Test func hostsAreSeparate() {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "a")
        cache.save(new, host: "b")
        #expect(flat(cache.load(host: "a")) == flat(old))
        #expect(flat(cache.load(host: "b")) == flat(new))
        #expect(cache.load(host: "c").isEmpty)
    }
}

struct IceServerCachedResolveTests {
    private final class Gate: @unchecked Sendable {
        private let sem = DispatchSemaphore(value: 0)
        func wait() { _ = sem.wait(timeout: .now() + 30) }
        func open() { sem.signal() }
    }

    @Test func freshResultWinsAndIsSaved() async {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "h")
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 5, cache: cache) { _ in new }
        #expect(result.source == .fresh)
        #expect(flat(result.addresses) == flat(new))
        #expect(flat(cache.load(host: "h")) == flat(new))
        #expect(result.summary == "stun addresses: fresh 2")
    }

    @Test func timeoutFallsBackToCache() async {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "h")
        let gate = Gate()
        defer { gate.open() }
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 0.2, cache: cache) { _ in
            gate.wait()
            return []
        }
        #expect(result.source == .cached)
        #expect(flat(result.addresses) == flat(old))
        #expect(result.summary == "stun addresses: cached 1 (lookup timed out or failed)")
    }

    @Test func timeoutWithEmptyCacheIsNone() async {
        let gate = Gate()
        defer { gate.open() }
        let result = await IceServerList.resolveStunAddresses(
            host: "h", timeout: 0.2, cache: StunAddressCache(defaults: makeDefaults())
        ) { _ in
            gate.wait()
            return []
        }
        #expect(result.source == .none)
        #expect(result.addresses.isEmpty)
        #expect(result.summary == "stun addresses: none")
    }

    @Test func failureFallsBackToCache() async {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "h")
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 5, cache: cache) { _ in [] }
        #expect(result.source == .cached)
        #expect(flat(result.addresses) == flat(old))
        #expect(flat(cache.load(host: "h")) == flat(old))
    }

    @Test func lateResultPopulatesCache() async throws {
        let cache = StunAddressCache(defaults: makeDefaults())
        let gate = Gate()
        let result = await IceServerList.resolveStunAddresses(host: "h", timeout: 0.2, cache: cache) { _ in
            gate.wait()
            return new
        }
        #expect(result.source == .none)
        gate.open()
        // Hang guard only: the late save is all that is checked, not its speed.
        let deadline = Date().addingTimeInterval(30)
        while cache.load(host: "h").isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(flat(cache.load(host: "h")) == flat(new))
    }

    @Test func lateEmptyResultLeavesCacheIntact() async throws {
        let cache = StunAddressCache(defaults: makeDefaults())
        cache.save(old, host: "h")
        let gate = Gate()
        let returning = Gate()
        _ = await IceServerList.resolveStunAddresses(host: "h", timeout: 0.2, cache: cache) { _ in
            gate.wait()
            defer { returning.open() }
            return []
        }
        gate.open()
        await offPool { returning.wait() }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(flat(cache.load(host: "h")) == flat(old))
    }
}
