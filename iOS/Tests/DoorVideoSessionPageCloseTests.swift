import Foundation
import Testing
import WebKit
@testable import GateOpener

/// Bead gateopener-1pm.8: `stop()` closes the page's peer connection before
/// blanking the page.
@MainActor
struct DoorVideoSessionPageCloseTests {
    /// A page whose `hangUp` counts its calls; `busyMs` makes it block.
    private static func page(busyMs: Int = 0) -> String {
        """
        <html><body><script>
        window.closed_ = 0;
        window.hangUp = function () {
          const end = Date.now() + \(busyMs);
          while (Date.now() < end) {}
          window.closed_ += 1;
        };
        window.__ready = true;
        </script></body></html>
        """
    }

    private func closeCount(_ webView: WKWebView) async -> Int? {
        try? await webView.callAsyncJavaScript(
            "return window.closed_ === undefined ? -1 : window.closed_;", contentWorld: .page
        ) as? Int
    }

    private func waitForCloseCount(_ expected: Int, _ webView: WKWebView) async -> Int? {
        var count: Int?
        for _ in 0..<200 {
            count = await closeCount(webView)
            if count == expected { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return count
    }

    private func pageCloseLines(_ session: DoorVideoSession) -> [String] {
        session.diagnostics.text.split(separator: "\n").map(String.init).filter { $0.contains("page close:") }
    }

    @Test func stopClosesThePageThenBlanksIt() async throws {
        let session = DoorVideoSession.debugStub()
        try await session.loadPageForTesting(Self.page())

        session.stop()
        #expect(session.state == .ended)

        // -1: the blank page has no `closed_`.
        #expect(await waitForCloseCount(-1, session.webView) == -1)
        #expect(pageCloseLines(session).count == 1)
        #expect(pageCloseLines(session).first?.hasSuffix("page close: done") == true)
    }

    /// MUTATION CHECK: without the generation guard the old stop blanks the
    /// restarted session's page, and the count reads -1.
    @Test func staleCloseDoesNotBlankAfterRestartOnSameInstance() async throws {
        let session = DoorVideoSession.debugStub(connectingDelay: 0.8, streamingDuration: 0.01)
        try await session.loadPageForTesting(Self.page())

        session.stop()
        // Same actor: start() bumps the generation before any completion runs.
        await session.start()

        #expect(await closeCount(session.webView) == 1)
        #expect(pageCloseLines(session).count == 1)
    }

    @Test func doubleStopClosesAndBlanksOnce() async throws {
        let session = DoorVideoSession.debugStub()
        try await session.loadPageForTesting(Self.page())

        session.stop()
        session.stop()

        #expect(await waitForCloseCount(-1, session.webView) == -1)
        try await Task.sleep(for: .milliseconds(700))
        #expect(pageCloseLines(session).count == 1)
    }

    @Test func stopBeforeLoadSkipsThePageClose() async throws {
        let session = DoorVideoSession.debugStub()

        session.stop()
        session.stop()
        try await Task.sleep(for: .milliseconds(700))

        #expect(session.state == .ended)
        #expect(pageCloseLines(session).isEmpty)
    }

    /// A page that does not answer in time is blanked by the safety timer,
    /// and the web view outlives the released session until then.
    @Test func unansweredCloseTimesOutAndOutlivesTheSession() async throws {
        var session: DoorVideoSession? = DoorVideoSession.debugStub()
        try await session?.loadPageForTesting(Self.page(busyMs: 2000))
        let diagnostics = try #require(session?.diagnostics)
        weak var webView = session?.webView

        session?.stop()
        session = nil
        #expect(webView != nil)

        for _ in 0..<200 where !diagnostics.text.contains("page close:") {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(diagnostics.text.contains("page close: timed out after 500ms"))
    }
}
