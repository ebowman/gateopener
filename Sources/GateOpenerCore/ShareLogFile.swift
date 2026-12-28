import Foundation

/// Pure naming and cleanup rules for the temporary `.txt` files the iOS app
/// hands to the share sheet (bead gateopener-4lb.4).
public enum ShareLogFile {
    public static let videoLogPrefix = "GateOpener-video-log-"
    public static let openHistoryPrefix = "GateOpener-open-history-"

    /// Files older than this are stale.
    public static let maxAge: TimeInterval = 24 * 60 * 60

    /// `<prefix><yyyyMMdd-HHmmss>.txt`
    public static func fileName(prefix: String, date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(prefix)\(formatter.string(from: date)).txt"
    }

    /// The files whose name starts with `prefix` and whose modification date
    /// is more than `maxAge` before `now`. A file with no known date is kept.
    public static func staleFiles(
        _ files: [(url: URL, modified: Date?)],
        prefix: String,
        now: Date
    ) -> [URL] {
        files.compactMap { file in
            guard file.url.lastPathComponent.hasPrefix(prefix),
                  let modified = file.modified,
                  now.timeIntervalSince(modified) > maxAge
            else { return nil }
            return file.url
        }
    }
}
