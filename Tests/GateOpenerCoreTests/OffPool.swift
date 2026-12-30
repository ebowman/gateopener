import Foundation

/// Runs a blocking `body` on a dedicated `Thread` and suspends until it
/// returns, so it never occupies a Swift cooperative-pool thread. That pool
/// has one thread per core and is shared by every test: one blocked thread
/// stalls unrelated tests (gateopener-3wz). Use this for any blocking wait in
/// a test (subprocess exit, semaphore, `flock`).
func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread { continuation.resume(returning: body()) }.start()
    }
}

/// `Process.waitUntilExit()` without blocking a cooperative-pool thread.
func waitUntilExitOffPool(_ process: Process) async {
    nonisolated(unsafe) let process = process
    await offPool { process.waitUntilExit() }
}
