import Foundation
import Testing
@testable import LumiKit

@MainActor
@Suite("Sites a person followed a link to (the only ones whose icon is asked for)")
struct FollowedHostsTests {
    let ana = AccountKey(serverURL: "https://notes.example.com", username: "ana")
    let bia = AccountKey(serverURL: "https://notes.example.com", username: "bia")

    /// Never the real defaults.
    func with(_ run: (UserDefaults) throws -> Void) rethrows {
        let name = "lumi-followed-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: icons)
        }
        try run(defaults)
    }

    /// A temp folder of this test.
    let icons = FileManager.default.temporaryDirectory.appendingPathComponent("lumi-site-icons-\(UUID().uuidString)", isDirectory: true)

    func url(_ s: String) -> URL { URL(string: s)! }

    @Test("by account, kept across launches, and only the name of the site")
    func perAccount() throws {
        try with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons)
            #expect(hosts.followed(url("https://WWW.Swift.org/docs?token=SEGREDO#x"), account: ana) == "www.swift.org")
            #expect(hosts.followed(url("https://www.swift.org/other"), account: ana) == nil, "not a new one")
            #expect(hosts.contains("www.swift.org", account: ana) && !hosts.contains("www.swift.org", account: bia))
            #expect(!hosts.contains("swift.org", account: ana))
            let again = FollowedHosts(defaults: defaults, icons: icons)
            #expect(again.contains("www.swift.org", account: ana))
            let kept = try #require(defaults.dictionary(forKey: FollowedHosts.key) as? [String: [String]])
            #expect(kept == [ana.keychainAccount: ["www.swift.org"]])
        }
    }

    @Test("what has no public name is not kept", arguments: ["mailto:a@b.example", "https://10.0.0.1/x", "http://localhost:3000", "file:///x"])
    func noHost(link: String) {
        with { defaults in
            #expect(FollowedHosts(defaults: defaults, icons: icons).followed(url(link), account: ana) == nil)
            #expect(defaults.object(forKey: FollowedHosts.key) == nil)
        }
    }

    @Test("bounded: the ones not followed for longest leave")
    func bounded() {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons)
            for i in 0..<FollowedHosts.limit { hosts.followed(url("https://s\(i).example/"), account: ana) }
            hosts.followed(url("https://s0.example/"), account: ana)
            hosts.followed(url("https://new.example/"), account: ana)
            #expect(hosts.contains("s0.example", account: ana) && hosts.contains("new.example", account: ana))
            #expect(!hosts.contains("s1.example", account: ana) && hosts.contains("s2.example", account: ana))
        }
    }

    @Test("sign-out erases the account's list, and only that one; so does an account that left while the app was closed")
    func erased() {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons)
            for a in [ana, bia] { hosts.followed(url("https://swift.org/"), account: a) }
            hosts.forget(ana)
            #expect(!hosts.contains("swift.org", account: ana) && hosts.contains("swift.org", account: bia))
            #expect(!FollowedHosts(defaults: defaults, icons: icons).contains("swift.org", account: ana))
            hosts.sweep(listed: [ana])
            #expect(defaults.object(forKey: FollowedHosts.key) == nil)
        }
    }

    @Test("turning the setting off erases every account's list")
    func settingOff() {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons)
            for a in [ana, bia] { hosts.followed(url("https://swift.org/"), account: a) }
            hosts.forgetAll()
            #expect(!hosts.contains("swift.org", account: ana) && !hosts.contains("swift.org", account: bia))
            #expect(defaults.object(forKey: FollowedHosts.key) == nil)
        }
    }

    @Test("the icon that came back is kept beside the list, by account, across launches; not for a site that is not on it")
    func iconKept() {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons), icon = FaviconStoreTests.png
            hosts.keep(icon, for: "swift.org", account: ana)
            #expect(!FileManager.default.fileExists(atPath: icons.path), "never followed, or erased while it was on its way")
            for a in [ana, bia] { hosts.followed(url("https://swift.org/"), account: a) }
            hosts.keep(icon, for: "swift.org", account: ana)
            hosts.keep(Data(count: FaviconStore.maxBytes + 1), for: "swift.org", account: bia)
            #expect(hosts.icon("swift.org", account: ana) == icon && hosts.icon("swift.org", account: bia) == nil)
            #expect(FollowedHosts(defaults: defaults, icons: icons).icon("swift.org", account: ana) == icon)
            #expect(hosts.icon("../swift.org", account: ana) == nil)
        }
    }

    @Test("icons are bounded in number and in bytes: the sites followed longest ago lose theirs")
    func iconsBounded() {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons), big = Data(count: FaviconStore.maxBytes)
            let fit = FollowedHosts.maxIconBytes / big.count
            for i in 0...fit {
                hosts.followed(url("https://s\(i).example/"), account: ana)
                hosts.keep(big, for: "s\(i).example", account: ana)
            }
            #expect(hosts.icon("s0.example", account: ana) == nil && hosts.contains("s0.example", account: ana))
            #expect(hosts.icon("s1.example", account: ana) == big && hosts.icon("s\(fit).example", account: ana) == big)
            for i in 0..<FollowedHosts.limit { hosts.followed(url("https://n\(i).example/"), account: ana) }
            let folder = try? FileManager.default.contentsOfDirectory(at: icons, includingPropertiesForKeys: nil).first
            #expect(folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } == [])
        }
    }

    @Test("the icons leave with the list: sign-out, the setting off, an account that left while the app was closed", arguments: ["signOut", "off", "sweep"])
    func iconsErased(how: String) {
        with { defaults in
            let hosts = FollowedHosts(defaults: defaults, icons: icons), icon = FaviconStoreTests.png
            for a in [ana, bia] {
                hosts.followed(url("https://swift.org/"), account: a)
                hosts.keep(icon, for: "swift.org", account: a)
            }
            switch how {
            case "signOut": hosts.forget(ana)
            case "off": hosts.forgetAll()
            default: hosts.sweep(listed: [bia])
            }
            let left = (try? FileManager.default.contentsOfDirectory(atPath: icons.path)) ?? []
            #expect(left.count == (how == "off" ? 0 : 1))
            #expect(hosts.icon("swift.org", account: ana) == nil && hosts.icon("swift.org", account: bia) == (how == "off" ? nil : icon))
        }
    }
}
