import Foundation

// MARK: - StunAddressCache

/// Remembers the last successful STUN host resolution (bead
/// gateopener-4lb.3): on a cold cellular start the 2s-bounded lookup in
/// `IceServerList` can time out, leaving only hostname URLs, and WebKit may
/// then gather no server-reflexive candidate in time.
///
/// One `UserDefaults` key per host, holding the addresses as `[family,
/// address]` pairs plus the save date.
///
/// `@unchecked Sendable`: the only stored state is an immutable reference to
/// `UserDefaults`, which is itself thread-safe.
public struct StunAddressCache: @unchecked Sendable {
    /// Entries older than this are ignored by `load`.
    public static let maxAge: TimeInterval = 30 * 24 * 60 * 60

    private static let keyPrefix = "stunAddressCache."
    private static let savedAtKey = "savedAt"
    private static let addressesKey = "addresses"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Remembers `addresses` for `host`. An empty array is ignored, so a
    /// failed lookup never erases a good copy.
    public func save(_ addresses: [(family: Int32, address: String)], host: String, now: Date = Date()) {
        guard !addresses.isEmpty else { return }
        let pairs: [[Any]] = addresses.map { [Int($0.family), $0.address] }
        let entry: [String: Any] = [Self.savedAtKey: now, Self.addressesKey: pairs]
        defaults.set(entry, forKey: Self.keyPrefix + host)
    }

    /// Returns the remembered addresses for `host`, or `[]` if there are
    /// none, the stored data is malformed, or it is older than `maxAge`.
    public func load(host: String, now: Date = Date()) -> [(family: Int32, address: String)] {
        guard let entry = defaults.dictionary(forKey: Self.keyPrefix + host),
              let savedAt = entry[Self.savedAtKey] as? Date,
              now.timeIntervalSince(savedAt) <= Self.maxAge,
              let pairs = entry[Self.addressesKey] as? [[Any]]
        else { return [] }

        var addresses: [(family: Int32, address: String)] = []
        for pair in pairs {
            guard pair.count == 2,
                  let rawFamily = pair[0] as? Int,
                  let family = Int32(exactly: rawFamily),
                  let address = pair[1] as? String,
                  !address.isEmpty
            else { return [] }
            addresses.append((family: family, address: address))
        }
        return addresses
    }
}
