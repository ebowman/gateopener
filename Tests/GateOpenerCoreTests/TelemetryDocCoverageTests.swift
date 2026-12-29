import Foundation
import Testing
@testable import GateOpenerCore

/// `docs/telemetry.md` must list every signal (a `### \`name\`` heading) and,
/// in that signal's section, every parameter key (a table row starting
/// `| \`key\` |`).
struct TelemetryDocCoverageTests {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String {
        let url = Self.repositoryRoot.appendingPathComponent(path)
        return try #require(
            try? String(contentsOf: url, encoding: .utf8),
            "\(path) is part of this repository but could not be read at \(url.path)")
    }

    /// The lines under `### \`name\``, up to the next heading.
    private func section(_ name: String, in document: String) -> [Substring]? {
        let lines = document.split(separator: "\n", omittingEmptySubsequences: false)
        guard let start = lines.firstIndex(of: "### `\(name)`") else { return nil }
        return Array(lines[(start + 1)...].prefix { !$0.hasPrefix("#") })
    }

    @Test func everySignalAndParameterKeyIsDocumented() throws {
        let document = try read("docs/telemetry.md")
        for signal in TelemetrySignal.catalogue {
            guard let lines = section(signal.name, in: document) else {
                Issue.record("docs/telemetry.md has no section \"### `\(signal.name)`\"")
                continue
            }
            for key in signal.parameters.keys.sorted() {
                #expect(
                    lines.contains { $0.hasPrefix("| `\(key)` |") },
                    "docs/telemetry.md: \(signal.name) has no row for `\(key)`")
            }
        }
    }

    /// Catches a new factory that was not added to the catalogue.
    @Test func catalogueHasEveryFactory() throws {
        let source = try read("Sources/GateOpenerCore/TelemetrySignal.swift")
        #expect(factoryNames(in: source).sorted() == TelemetrySignal.catalogue.map(\.name).sorted())
    }

    @Test func factoryScanToleratesANameOnTheNextLine() {
        let source = """
            TelemetrySignal("GateOpener.same.line", [:])
            TelemetrySignal(
                "GateOpener.next.line", [:])
            """
        #expect(factoryNames(in: source) == ["GateOpener.same.line", "GateOpener.next.line"])
    }

    /// The signal names constructed in `source`.
    private func factoryNames(in source: String) -> [String] {
        source.matches(of: /TelemetrySignal\(\s*"(GateOpener\.[A-Za-z.]+)"/).map { String($0.1) }
    }
}
