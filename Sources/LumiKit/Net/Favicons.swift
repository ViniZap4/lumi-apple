import Foundation

// Favicons before external links (batch 1203). The client never contacts
// the linked site: icons come from the account's own server,
// `GET /api/favicons/:host` (session auth), which fetches, checks and
// caches them. That server contacts the site, so only hosts the person
// followed a link to are asked for (`FollowedHosts`). Memory only (no disk, nothing to wipe beyond `clear()` on
// sign-out). A local-only book has no server, so it always shows the
// generic globe.

/// The host part of an external link as the favicon endpoint takes it.
public enum FaviconHost {
    /// `https://Bücher.example/x?y` → `xn--bcher-kva.example`. nil for
    /// anything that is not an http(s) link to a DNS name: mailto, file,
    /// lumi:, relative paths, IP literals, `localhost`, single labels.
    public static func of(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard let raw = url.host(percentEncoded: false) ?? url.host else { return nil }
        return normalize(raw)
    }

    /// `of(_:)` for a written destination (`https://…` text).
    public static func of(_ destination: String) -> String? {
        let t = destination.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        if let u = URL(string: t) { return of(u) }
        // A non-ASCII host the URL parser refused: take it by hand.
        let rest = t.drop(while: { $0 != "/" }).dropFirst(2)
        let authority = rest.prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
        let hostPort = authority.split(separator: "@").last.map(String.init) ?? ""
        if hostPort.hasPrefix("[") { return nil }
        return normalize(String(hostPort.split(separator: ":").first ?? ""))
    }

    /// Lowercase, IDNA (punycode) per label, validated: `[a-z0-9-]` labels
    /// of 1–63, at least two, ≤ 253 total, not all-numeric (no IPv4).
    public static func normalize(_ host: String) -> String? {
        var h = host.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("[") || h.contains(":") { return nil }  // IPv6 literal
        if h.hasSuffix(".") { h.removeLast() }
        h = h.lowercased()
        guard !h.isEmpty, h != "localhost" else { return nil }
        var labels: [String] = []
        for part in h.split(separator: ".", omittingEmptySubsequences: false) {
            let label = String(part)
            guard !label.isEmpty else { return nil }
            if label.unicodeScalars.allSatisfy(\.isASCII) {
                labels.append(label)
            } else {
                guard let p = Punycode.encode(label) else { return nil }
                labels.append("xn--" + p)
            }
        }
        guard labels.count >= 2 else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        for l in labels {
            guard l.count <= 63, l.allSatisfy({ allowed.contains($0) }), !l.hasPrefix("-"), !l.hasSuffix("-") else { return nil }
        }
        // Dotted digits are an IPv4 literal (the endpoint takes names).
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return nil }
        if let last = labels.last, last.allSatisfy(\.isNumber) { return nil }
        let out = labels.joined(separator: ".")
        return out.count <= 253 ? out : nil
    }
}

/// RFC 3492 punycode (encode only), for IDNA hosts.
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    private static func digit(_ d: Int) -> Character {
        Character(UnicodeScalar(UInt8(d < 26 ? d + 97 : d + 22)))
    }

    private static func adapt(_ delta: Int, _ numPoints: Int, _ first: Bool) -> Int {
        var delta = first ? delta / damp : delta / 2
        delta += delta / numPoints
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }

    static func encode(_ input: String) -> String? {
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var out = String(scalars.filter { $0 < 0x80 }.map { Character(UnicodeScalar(UInt8($0))) })
        let b = out.count
        var h = b
        if b > 0 { out.append("-") }
        var n = initialN, delta = 0, bias = initialBias
        while h < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { return nil }
            let (mul, o1) = (m - n).multipliedReportingOverflow(by: h + 1)
            guard !o1 else { return nil }
            delta += mul
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        out.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    out.append(digit(q))
                    bias = adapt(delta, h + 1, h == b)
                    delta = 0
                    h += 1
                }
            }
            delta += 1
            n += 1
        }
        return out
    }
}

/// Asks the account's server for a site's icon when the person follows a
/// link to it (`?followed=1`), and at no other time: what is drawn comes
/// from `FollowedHosts`, on this device. Answers stay in memory (LRU by
/// host), so following again soon asks for nothing. 200 → bytes (cached for the response's max-age, one
/// day by default); 404 → none (one day); anything else (401, 429,
/// network) → none, retried only after a back-off, so a page of links
/// never turns into a request storm.
public actor FaviconStore {
    public static let shared = FaviconStore()

    /// One request; tests inject a stub.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let maxBytes = 64 * 1024
    static let hitTTL: TimeInterval = 86_400
    static let missTTL: TimeInterval = 86_400
    static let errorBackoff: TimeInterval = 300

    private struct Entry {
        var data: Data?
        var etag: String?
        var until: Date
        var tick: UInt64
    }

    private let fetch: Fetch
    private let capacity: Int
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var inflight: [String: Task<Data?, Never>] = [:]
    private var tick: UInt64 = 0
    /// Requests sent (tests).
    public private(set) var requests = 0

    public init(capacity: Int = 256, fetch: Fetch? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.capacity = max(8, capacity)
        self.now = now
        if let fetch {
            self.fetch = fetch
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.httpShouldSetCookies = false
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 10
            let session = URLSession(configuration: cfg)
            self.fetch = { req in try await session.data(for: req) }
        }
    }

    static func key(_ server: URL, _ host: String) -> String {
        server.absoluteString.lowercased() + "\u{1}" + host
    }

    /// The favicon of `host` through `server` (the account's base URL),
    /// or nil (none, not allowed, failing). `host` must come from
    /// `FaviconHost`; anything else is refused without a request.
    /// Only for the moment the person follows a link to it: never call it to
    /// draw one.
    public func followed(host: String, server: URL, token: String?) async -> Data? {
        guard FaviconHost.normalize(host) == host else { return nil }
        let key = Self.key(server, host)
        tick &+= 1
        if var e = entries[key] {
            e.tick = tick
            entries[key] = e
            if e.until > now() { return e.data }
        }
        if let running = inflight[key] { return await running.value }
        let etag = entries[key]?.etag
        let stale = entries[key]?.data
        let task = Task { await self.load(key: key, host: host, server: server, token: token, etag: etag, stale: stale) }
        inflight[key] = task
        let out = await task.value
        inflight[key] = nil
        return out
    }

    /// Cached bytes without a request (nil when unknown or none).
    public func cached(host: String, server: URL) -> Data? {
        guard let e = entries[Self.key(server, host)], e.until > now() else { return nil }
        return e.data
    }

    /// Drop everything (sign-out, session ended).
    public func clear() {
        entries.removeAll()
        for t in inflight.values { t.cancel() }
        inflight.removeAll()
    }

    private func load(key: String, host: String, server: URL, token: String?, etag: String?, stale: Data?) async -> Data? {
        guard let url = LumiAPIClient.endpoint(server, "/api/favicons/" + host + "?followed=1") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpShouldHandleCookies = false
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        if let token { req.setValue(token, forHTTPHeaderField: "X-Lumi-Token") }
        if let etag, stale != nil { req.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        requests += 1
        let result: (Data, URLResponse)
        do { result = try await fetch(req) } catch {
            store(key, nil, etag: nil, ttl: Self.errorBackoff)
            return nil
        }
        guard let http = result.1 as? HTTPURLResponse else {
            store(key, nil, etag: nil, ttl: Self.errorBackoff)
            return nil
        }
        let ttl = Self.maxAge(http) ?? Self.hitTTL
        switch http.statusCode {
        case 200:
            let data = result.0
            guard !data.isEmpty, data.count <= Self.maxBytes, Self.isImage(data) else {
                store(key, nil, etag: nil, ttl: Self.missTTL)
                return nil
            }
            store(key, data, etag: http.value(forHTTPHeaderField: "ETag"), ttl: ttl)
            return data
        case 304:
            store(key, stale, etag: etag, ttl: ttl)
            return stale
        case 404:
            store(key, nil, etag: nil, ttl: Self.missTTL)
            return nil
        case 429:
            let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? Self.errorBackoff
            store(key, nil, etag: nil, ttl: min(max(wait, 30), 3_600))
            return nil
        default:
            store(key, nil, etag: nil, ttl: Self.errorBackoff)
            return nil
        }
    }

    private func store(_ key: String, _ data: Data?, etag: String?, ttl: TimeInterval) {
        tick &+= 1
        entries[key] = Entry(data: data, etag: etag, until: now().addingTimeInterval(ttl), tick: tick)
        if entries.count > capacity {
            let drop = entries.sorted { $0.value.tick < $1.value.tick }.prefix(entries.count - capacity)
            for (k, _) in drop { entries.removeValue(forKey: k) }
        }
    }

    static func maxAge(_ r: HTTPURLResponse) -> TimeInterval? {
        guard let cc = r.value(forHTTPHeaderField: "Cache-Control")?.lowercased() else { return nil }
        for part in cc.split(separator: ",") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("max-age="), let v = TimeInterval(p.dropFirst(8)), v > 0 { return min(v, 7 * 86_400) }
        }
        return nil
    }

    /// png / ico / gif / webp / jpeg by magic bytes (never SVG or HTML).
    static func isImage(_ d: Data) -> Bool {
        let b = [UInt8](d.prefix(12))
        guard b.count >= 4 else { return false }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }               // png
        if b.starts(with: [0x00, 0x00, 0x01, 0x00]) { return true }               // ico
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return true }               // gif
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return true }                     // jpeg
        if b.count >= 12, b.starts(with: [0x52, 0x49, 0x46, 0x46]), Array(b[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return true } // webp
        return false
    }
}
