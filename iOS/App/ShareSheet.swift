import SwiftUI
import UIKit
import GateOpenerCore

/// One snapshot of something to share (bead gateopener-4lb.4). Held in
/// `@State` and presented with `.sheet(item:)`, so later re-renders cannot
/// change or drop what is being shared.
struct ShareRequest: Identifiable {
    enum Content: Equatable {
        case file(URL)
        case text(String)
    }

    let id = UUID()
    let content: Content

    /// Writes `text` to a `.txt` file in `directory`, falling back to sharing
    /// the string itself if the write fails. `nil` when there is nothing to
    /// share.
    static func make(
        text: String?,
        prefix: String,
        date: Date = Date(),
        directory: URL = FileManager.default.temporaryDirectory
    ) -> ShareRequest? {
        guard let text, !text.isEmpty else { return nil }
        let url = directory.appendingPathComponent(ShareLogFile.fileName(prefix: prefix, date: date))
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return ShareRequest(content: .file(url))
        } catch {
            return ShareRequest(content: .text(text))
        }
    }

    /// Deletes files with `prefix` in `directory` older than
    /// `ShareLogFile.maxAge`. Best effort.
    static func removeStaleFiles(
        prefix: String,
        now: Date = Date(),
        directory: URL = FileManager.default.temporaryDirectory
    ) {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let files = urls.map {
            (url: $0, modified: try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }
        for url in ShareLogFile.staleFiles(files, prefix: prefix, now: now) {
            try? manager.removeItem(at: url)
        }
    }
}

/// `UIActivityViewController` for use inside `.sheet(item:)`.
struct ActivityView: UIViewControllerRepresentable {
    let request: ShareRequest

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let item: Any = switch request.content {
        case .file(let url): url
        case .text(let text): text
        }
        return UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension View {
    /// The share sheet plus the "nothing could be prepared" alert.
    func logShareSheet(request: Binding<ShareRequest?>, failed: Binding<Bool>) -> some View {
        sheet(item: request) { ActivityView(request: $0) }
            .alert("Could not prepare the log for sharing", isPresented: failed) {
                Button("OK", role: .cancel) {}
            }
    }
}
