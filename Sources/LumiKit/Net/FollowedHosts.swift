import CryptoKit
import Foundation

/// The sites a person followed a link to, on this device, by account. Only
/// these get their icon: a server that has no icon of a host goes and asks
/// that host, so asking because a note was drawn would tell whoever wrote
/// the link that it was read. A link in a note is not a visit.
///
/// Names of sites and nothing else (no address, no time), the newest first
/// and bounded, and beside them the icon that came back when a link was
/// followed: what is drawn comes from here, and drawing asks nobody. They
/// leave with the account (LGPD) and are never sent.
@MainActor
public final class FollowedHosts {
    public static let shared = FollowedHosts(defaults: .standard, icons: iconsFolder())

    static let key = "lumi.followedHosts"
    /// Hosts kept for one account.
    public static let limit = 200
    /// Bytes of icons kept for one account.
    public static let maxIconBytes = 4 << 20

    private let defaults: UserDefaults
    /// `<account>/<host>`, the account by its hash.
    private let icons: URL
    private var lists: [String: [String]]

    /// `icons` belongs to this class: whatever has no list is removed.
    public init(defaults: UserDefaults, icons: URL) {
        self.defaults = defaults
        self.icons = icons
        lists = defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    public func contains(_ host: String, account: AccountKey) -> Bool {
        lists[account.keychainAccount]?.contains(host) == true
    }

    /// The person followed `url` as `account`. Returns the host when it is
    /// a new one: its icon may be asked for from now on.
    @discardableResult
    public func followed(_ url: URL, account: AccountKey) -> String? {
        guard let host = FaviconHost.of(url) else { return nil }
        let before = lists[account.keychainAccount] ?? []
        guard before.first != host else { return nil }
        let now = [host] + before.filter { $0 != host }
        lists[account.keychainAccount] = Array(now.prefix(Self.limit))
        for old in now.dropFirst(Self.limit) { try? FileManager.default.removeItem(at: file(old, account)) }
        save()
        return before.contains(host) ? nil : host
    }

    // MARK: Icons

    private static func iconsFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("lumi/site-icons", isDirectory: true)
    }

    private static func name(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func folder(_ account: AccountKey) -> URL {
        icons.appendingPathComponent(Self.name(account.keychainAccount), isDirectory: true)
    }

    /// A host has only letters, digits, `-` and `.` (`FaviconHost`), and
    /// does not start with a dot.
    private func file(_ host: String, _ account: AccountKey) -> URL { folder(account).appendingPathComponent(host) }

    /// The icon kept for a site this account followed a link to.
    public func icon(_ host: String, account: AccountKey) -> Data? {
        guard contains(host, account: account), let data = try? Data(contentsOf: file(host, account)),
              data.count <= FaviconStore.maxBytes else { return nil }
        return data
    }

    /// What came back when the person followed a link. Nothing is kept for a
    /// site that left the list meanwhile (sign-out, the setting off). Over
    /// the limit, the icons of the sites followed longest ago leave.
    public func keep(_ icon: Data, for host: String, account: AccountKey) {
        guard contains(host, account: account), !icon.isEmpty, icon.count <= FaviconStore.maxBytes else { return }
        var dir = folder(account)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var no = URLResourceValues()
            no.isExcludedFromBackup = true
            try? dir.setResourceValues(no)
            try icon.write(to: file(host, account), options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(host, account).path)
        } catch { return }
        var left = Self.maxIconBytes
        for h in lists[account.keychainAccount] ?? [] {
            let f = file(h, account)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? Int else { continue }
            if size > left { try? FileManager.default.removeItem(at: f) } else { left -= size }
        }
    }

    /// Removes the folders of accounts that have no list.
    private func sweepIcons() {
        let keep = Set(lists.keys.map(Self.name))
        for n in (try? FileManager.default.contentsOfDirectory(atPath: icons.path)) ?? [] where !keep.contains(n) {
            try? FileManager.default.removeItem(at: icons.appendingPathComponent(n))
        }
    }

    // MARK: Leaving

    /// The account signed out, or left.
    public func forget(_ account: AccountKey) {
        try? FileManager.default.removeItem(at: folder(account))
        if lists.removeValue(forKey: account.keychainAccount) != nil { save() }
    }

    /// The setting was turned off: nothing is kept for any account.
    public func forgetAll() {
        if !lists.isEmpty { lists = [:]; save() }
        try? FileManager.default.removeItem(at: icons)
    }

    /// Start: accounts that left while the app was closed.
    public func sweep(listed: Set<AccountKey>) {
        let keep = Set(listed.map(\.keychainAccount)), left = lists.filter { keep.contains($0.key) }
        if left.count != lists.count { lists = left; save() }
        sweepIcons()
    }

    private func save() {
        if lists.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(lists, forKey: Self.key) }
    }
}
