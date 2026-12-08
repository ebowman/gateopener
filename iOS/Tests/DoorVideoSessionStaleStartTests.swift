import Foundation
import Testing
import GateOpenerCore
@testable import GateOpener

/// Bead gateopener-jse: an earlier `start()` still suspended at an `await`
/// must go inert once `stop()` + a second `start()` have run.
///
/// Uses a gate client whose `discover` suspends until released, so the first
/// `start()` is parked inside `resolveCameraEndpointId()`.
@MainActor
struct DoorVideoSessionStaleStartTests {
    /// `discover` blocks until `release(_:)` is called for that call index.
    final class SuspendingGateOpening: GateOpening, @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var results: [Int: Bool] = [:]

        private func register(_ c: CheckedContinuation<Void, Never>) {
            lock.lock(); waiters.append(c); lock.unlock()
        }
        var waiterCount: Int {
            lock.lock(); defer { lock.unlock() }
            return waiters.count
        }
        private func take(at index: Int) -> CheckedContinuation<Void, Never> {
            lock.lock(); defer { lock.unlock() }
            return waiters[index]
        }
        func release(_ index: Int) { take(at: index).resume() }

        func discover(aptId: String?) async throws -> [Endpoint] {
            await withCheckedContinuation { register($0) }
            throw FakeGateOpening.FakeGateOpeningError.forcedFailure
        }
        func open(endpointId: String) async throws {}
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    /// MUTATION CHECK: with the pre-fix `guard !hasStopped` logic (no
    /// generation token) the first start's `catch` would set
    /// `.failed("Could not reach door camera")` over the second attempt's
    /// `.connecting`, failing the first `#expect` after releasing call 0.
    @Test func staleStartAfterStopThenRestartDoesNotTouchNewAttempt() async {
        let suspending = SuspendingGateOpening()
        let defaults = UserDefaults(suiteName: "DoorVideoSessionStaleStartTests-\(UUID().uuidString)")!
        let session = DoorVideoSession(
            tokenManager: TokenManager(api: ComelitAPI(), credentialStore: InMemoryCredentialStore()),
            gateClient: suspending,
            appSettings: AppSettings(defaults: defaults),
            registry: DoorVideoSessionRegistry()
        )

        let first = Task { @MainActor in await session.start() }
        await waitUntil { suspending.waiterCount >= 1 }
        #expect(suspending.waiterCount == 1)

        session.stop()
        #expect(session.state == .ended)

        let second = Task { @MainActor in await session.start() }
        await waitUntil { suspending.waiterCount >= 2 }
        #expect(suspending.waiterCount == 2)
        #expect(session.state == .connecting)

        // Release the STALE first attempt: it must exit without mutating.
        suspending.release(0)
        await first.value
        #expect(session.state == .connecting)

        // The live second attempt still owns the session and fails normally.
        suspending.release(1)
        await second.value
        #expect(session.state == .failed("Could not reach door camera"))
    }
}
