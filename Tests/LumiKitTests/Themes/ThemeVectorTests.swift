import Foundation
import Testing
@testable import LumiKit

/// spec/vectors/themes: reading, resolving, choosing and importing give what
/// every other client gives.
@Suite("Theme files (spec/vectors/themes)")
struct ThemeVectorTests {
    typealias Case = [String: Any]

    static let dir: URL = {
        let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"].map { URL(fileURLWithPath: $0) }
        return (env ?? ThemeCatalogTests.spec).appendingPathComponent("vectors/themes")
    }()

    static func doc(_ name: String) throws -> Case? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try JSONSerialization.jsonObject(with: d) as? Case
    }

    /// No cases is a failure: a runner that finds no file checks nothing.
    static func cases(_ name: String) throws -> [Case] {
        let l = try doc(name + ".cases.json")?["cases"] as? [Case] ?? []
        try #require(!l.isEmpty, "no cases in \(name).cases.json")
        return l
    }

    /// The case's file, padded with a comment up to `pad` bytes.
    static func file(_ c: Case) -> (Data, String) {
        var d = Data((c["text"] as? String ?? "").utf8)
        if let pad = c["pad"] as? Int, d.count < pad { d.append(Data(repeating: 0x23, count: pad - d.count)) }
        return (d, c["stem"] as? String ?? "case")
    }

    static func diags(_ l: [ThemeDiag]) -> [[String: String]] {
        l.map { d in
            var o = ["code": d.code]
            if let n = d.line { o["line"] = "\(n)" }
            for (k, v) in [("key", d.key), ("value", d.value), ("to", d.to)] where !v.isEmpty { o[k] = v }
            if let r = d.ratio { o["ratio"] = "\(r)" }
            if let f = d.floor { o["floor"] = "\(f)" }
            return o
        }
    }

    /// Texts are equal, colours to 1 per channel, ratios to 0.01.
    static func same(_ got: [ThemeDiag], _ want: Any?) -> Bool {
        let g = diags(got), w = want as? [Case] ?? []
        return g.count == w.count && zip(g, w).allSatisfy { a, b in
            Set(a.keys) == Set(b.keys) && a.allSatisfy { k, v in
                let x = b[k]!
                if k == "ratio" || k == "floor" { return abs(Double(v)! - ((x as? NSNumber)?.doubleValue ?? -1)) < 0.0101 }
                let t = (x as? String) ?? "\(x)"
                return v == t || near(v, t)
            }
        }
    }

    static func near(_ a: String, _ b: String) -> Bool {
        guard a.hasPrefix("#"), b.hasPrefix("#"), let x = ThemeColor(hex: a), let y = ThemeColor(hex: b) else { return a == b }
        return abs(x.r - y.r) <= 1 && abs(x.g - y.g) <= 1 && abs(x.b - y.b) <= 1
    }

    static func shape(_ f: ThemeFile) -> Case {
        var o: Case = ["id": f.id, "name": f.name]
        o["author"] = f.author
        o["appearance"] = f.appearance?.rawValue
        o["extends"] = f.extends
        o["pair"] = f.pair
        do { o["slots"] = Dictionary(uniqueKeysWithValues: f.slots.map { ($0.rawValue, $1.hex) }) }
        if !f.logo.isEmpty { o["logo"] = f.logo.map(\.hex) }
        if !f.strong.isEmpty { o["strong"] = Dictionary(uniqueKeysWithValues: f.strong.map { ($0.rawValue, $1.hex) }) }
        if f.fillBackground { o["fill_background"] = true }
        return o
    }

    @Test("parse.cases.json: the file, its errors and its warnings")
    func parse() throws {
        for c in try Self.cases("parse") {
            let (d, stem) = Self.file(c), r = ThemeReader.read(d, stem: stem), w = try #require(c["expect"] as? Case), name = c["name"] as? String ?? ""
            var want = w["file"] as? Case ?? [:]
            if !want.isEmpty, !(want["slots"] is Case) { want["slots"] = [String: String]() }
            #expect((r.file.map(Self.shape) ?? [:]) as NSDictionary == want as NSDictionary, "\(name)")
            #expect(Self.same(r.errors, w["errors"]), "\(name): \(Self.diags(r.errors))")
            #expect(Self.same(r.warnings, w["warnings"]), "\(name): \(Self.diags(r.warnings))")
            // §3.4: what lumi writes reads as the same theme
            if let f = r.file, !f.isLegacy {
                let again = ThemeReader.read(Data(f.text().utf8), stem: "other")
                #expect(again.file == f && again.warnings.isEmpty, "\(name)")
            }
        }
    }

    @Test("resolve and legacy: every colour, logo, ink and tone", arguments: ["resolve", "legacy"])
    func resolve(_ set: String) throws {
        for c in try Self.cases(set) {
            let (d, stem) = Self.file(c), r = ThemeResolver.load(d, stem: stem), w = try #require(c["expect"] as? Case), name = c["name"] as? String ?? ""
            #expect(Self.same(r.errors, w["errors"]), "\(name): \(Self.diags(r.errors))")
            #expect(Self.same(r.warnings, w["warnings"]), "\(name): \(Self.diags(r.warnings))")
            guard let want = w["theme"] as? Case, let t = r.theme else {
                #expect(w["theme"] == nil && r.theme == nil, "\(name)")
                continue
            }
            #expect(t.id == want["id"] as? String && t.name() == want["name"] as? String && t.appearance.rawValue == want["appearance"] as? String, "\(name)")
            #expect(t.isPersonal)
            for (k, v) in want["slots"] as? [String: String] ?? [:] {
                let got = t.colors[try #require(ThemeSlot(rawValue: k))].hex
                #expect(Self.near(got, v), "\(name): \(k) \(got) \(v)")
            }
            #expect(zip(t.colors.logo, want["logo"] as? [String] ?? []).allSatisfy { Self.near($0.hex, $1) } && (want["logo"] as? [String])?.count == 6, "\(name)")
            #expect(Self.near(t.colors.ink4.hex, want["ink-4"] as? String ?? ""), "\(name)")
            for (k, v) in want["tones"] as? [String: [String: String]] ?? [:] {
                let g = t.colors.tone(try #require(ThemeTone(rawValue: k)))
                for (part, x) in [("icon", g.icon), ("text", g.text), ("soft", g.soft), ("strong", g.strong), ("on-strong", g.onStrong), ("on", g.on)] {
                    #expect(Self.near(x.hex, v[part] ?? ""), "\(name): \(k) \(part) \(x.hex) \(v[part] ?? "")")
                }
            }
        }
    }

    @Test("choose.cases.json: which file is used, which one a built-in, which one the default")
    func choose() throws {
        for c in try Self.cases("choose") {
            let files = (c["files"] as? [[String: String]] ?? []).reduce(into: [String: Data]()) { $0[$1["name"]!] = Data($1["text"]!.utf8) }
            let entries = ThemeFiles.marked(ThemeFiles.names(files.keys).map { ThemeFiles.entry($0, files[$0]!) })
            let w = try #require(c["expect"] as? Case), name = c["name"] as? String ?? "", want = w["entries"] as? [Case] ?? []
            #expect(entries.count == want.count, "\(name)")
            for (e, x) in zip(entries, want) {
                #expect(e.file == x["file"] as? String && (e.theme?.id ?? "") == x["id"] as? String ?? "", "\(name)")
                #expect((e.shadowedBy != nil) == (x["shadowed"] as? Bool ?? false) && (e.replaces ? e.theme?.id : nil) == x["replaces"] as? String, "\(name)")
                #expect(Self.same(e.errors, x["errors"]) && Self.same(e.warnings, x["warnings"]), "\(name)")
            }
            let dark = c["slot"] as? String == "dark", id = c["id"] as? String ?? "", choice = try #require(w["choice"] as? Case)
            let got = ThemeChoice(dark: dark ? id : nil, light: dark ? nil : id)
                .theme(dark ? .dark : .light, default: dark ? "lumi-noite" : "lumi-dia") { ThemeFiles.theme($0, in: entries) }
            let from = got.theme.isPersonal ? "file" : got.missing == nil ? "builtin" : "fallback"
            #expect(got.theme.id == choice["id"] as? String && got.missing == choice["missing"] as? String && from == choice["from"] as? String, "\(name): \(got.theme.id) \(from)")
        }
        let f = try #require(try Self.doc("choose.cases.json")?["free_id"] as? Case)
        let taken = Set(f["taken"] as! [String]), named = Set(f["named"] as! [String])
        for c in f["cases"] as! [[String: String]] {
            #expect(ThemeFiles.freeID(c["id"]!) { taken.contains($0) || named.contains($0) || ThemeCatalog.theme($0) != nil } == c["expect"])
        }
    }

    @Test("detect.cases.json: by content")
    func detect() throws {
        for c in try Self.cases("detect") {
            #expect(ThemeImport.detect(Data((c["text"] as! String).utf8))?.rawValue ?? "" == c["expect"] as? String, "\(c["name"] ?? "")")
        }
    }

    @Test("import.cases.json: iTerm, Alacritty, base16, base24 and VS Code")
    func importing() throws {
        for c in try Self.cases("import") {
            let r = ThemeImport.read(Data((c["text"] as! String).utf8), filename: c["file"] as! String)
            let w = try #require(c["expect"] as? Case), name = c["name"] as? String ?? "", e = w["error"] as? Case
            #expect(r.format?.rawValue ?? "" == w["format"] as? String ?? "", "\(name)")
            #expect(r.error?.code == e?["code"] as? String && (r.error?.value ?? "") == e?["value"] as? String ?? "", "\(name): \(String(describing: r.error))")
            let want = w["themes"] as? [Case] ?? []
            #expect(r.themes.count == want.count, "\(name)")
            for (t, x) in zip(r.themes, want) {
                let text = x["text"] as! String, a = try #require(ThemeReader.read(Data(t.file.text().utf8), stem: "x").file), b = try #require(ThemeReader.read(Data(text.utf8), stem: "x").file)
                var (p, q) = (a, b)
                (p.slots, q.slots) = ([:], [:])
                #expect(p == q && a.slots.keys == b.slots.keys && a.slots.allSatisfy { Self.near($1.hex, b.slots[$0]!.hex) }, "\(name): \(t.file.text())")
                #expect(Dictionary(uniqueKeysWithValues: t.from.map { ($0.rawValue, $1) }) == x["from"] as? [String: String], "\(name)")
            }
        }
    }

    @Test("messages.json: the same sentences, in both languages; values go in as text")
    func messages() throws {
        let m = try #require(try Self.doc("messages.json"))
        for (group, prefix) in [("errors", "error"), ("warnings", "warning"), ("import", "import"), ("notices", "notice")] {
            let texts = m[group] as? [[String: String]] ?? []
            #expect(!texts.isEmpty, "\(group)")
            for x in texts where x["code"] != "missing" {
                for l in ResolvedLanguage.allCases { #expect(L10n.tr("settings.theme.\(prefix).\(x["code"]!)", language: l) == x[l.rawValue]) }
            }
        }
        let d = ThemeDiag("bad_color", line: 4, key: "{value}", value: "%@ {key}")
        #expect(d.message(.error, .en) == "Line 4: \"%@ {key}\" is not a colour for {value}. Use #rrggbb.")
        #expect(ThemeDiag("bad_id", key: "id").message(.error, .ptBR) == "O id só aceita a a z, 0 a 9 e \"-\", até 40 caracteres.")
        #expect(ThemeDiag("text_unreadable", ratio: 1.14).message(.error, .ptBR).contains("1,14:1") && ThemeDiag("text_unreadable", ratio: 1.14).message(.error, .en).contains(1.14.formatted(.number.locale(L10n.locale(for: .en))) + ":1"))
        #expect(ThemeDiag("import_invalid").message(.import, format: "iTerm", .en) == "This iTerm file is damaged or incomplete.")
    }
}
