import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Presses finished in a process that must not start the telemetry SDK (a
/// widget/intent extension), held in the App Group until the app sends them.
/// One JSON object of closed-enum raw values per line, at most `capacity`,
/// oldest dropped. Unreadable or invalid content counts as empty. I/O errors
/// are swallowed: telemetry must never affect an open.
public struct OpenPressQueue: Sendable {
    public static let defaultCapacity = 50

    private let fileURL: URL
    private let capacity: Int

    public init(fileURL: URL, capacity: Int = OpenPressQueue.defaultCapacity) {
        self.fileURL = fileURL
        self.capacity = capacity
    }

    /// Never waits: if another process holds the file, the entry is dropped,
    /// so that telemetry cannot delay an intent.
    public func append(_ press: FinishedOpenPress) {
        withLockedFile(wait: false) { presses in
            presses.append(press)
            presses = Array(presses.suffix(capacity))
        }
    }

    /// Empties the queue and records what was in it. While `isOptedIn` is
    /// false the presses are discarded unsent.
    public func drain(into recorder: TelemetryRecorder, isOptedIn: Bool) {
        var drained: [FinishedOpenPress] = []
        withLockedFile(wait: true) { presses in
            drained = presses
            presses = []
        }
        guard isOptedIn else { return }
        for press in drained { recorder.record(press.signal) }
    }

    /// Read-modify-write under an exclusive `flock`, shared by app and
    /// extension. Creates the file if it is missing. With `wait` false, does
    /// nothing when the lock is taken.
    private func withLockedFile(wait: Bool, _ body: (inout [FinishedOpenPress]) -> Void) {
        let fd = fileURL.path.withCString { open($0, O_RDWR | O_CREAT, 0o644) }
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else { return }
        defer { flock(fd, LOCK_UN) }

        let data = (try? handle.readToEnd()) ?? Data()
        var presses = data.split(separator: 0x0A).suffix(capacity).compactMap { line -> FinishedOpenPress? in
            guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(line)) else { return nil }
            return FinishedOpenPress(fields: fields)
        }
        body(&presses)

        var rewritten = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for press in presses {
            guard let line = try? encoder.encode(press.signal.parameters) else { continue }
            rewritten.append(line)
            rewritten.append(0x0A)
        }
        guard (try? handle.truncate(atOffset: 0)) != nil, (try? handle.seek(toOffset: 0)) != nil else { return }
        try? handle.write(contentsOf: rewritten)
    }
}
