import Foundation
import Testing
@testable import LumiKit

/// Locates `spec/vectors/settings` (same search as `OpsSpecDir`).
enum SettingsSpecDir {
    static let url: URL? = {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var bases = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { bases.insert(URL(fileURLWithPath: env), at: 0) }
        for base in bases where FileManager.default.fileExists(atPath: base.appendingPathComponent("vectors/settings/migrate.cases.json").path) {
            return base
        }
        return nil
    }()

    static func json(_ rel: String) throws -> SettingValue {
        let data = try Data(contentsOf: #require(url).appendingPathComponent(rel))
        return SettingValue.from(json: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    static func text(_ rel: String) throws -> String {
        try String(contentsOf: #require(url).appendingPathComponent(rel), encoding: .utf8)
    }
}

@Suite("Settings: shared vectors", .enabled(if: SettingsSpecDir.url != nil))
struct SettingsVectorTests {
    let reg = SettingsRegistry.shared

    @Test("the compiled registry matches spec/settings/registry.yaml")
    func registryDrift() throws {
        let doc = try SettingsYAML.parse(SettingsSpecDir.text("settings/registry.yaml"))
        let spec = try #require(SettingsRegistry(document: doc))
        #expect(spec.version == reg.version)
        #expect(spec.sections == reg.sections)
        #expect(!reg.sections.isEmpty)
        #expect(spec.rows.count == reg.rows.count)
        for (a, b) in zip(spec.rows, reg.rows) { #expect(a == b, "row \(a.id) drifted: run scripts/gen-settings-registry.rb") }
    }

    @Test("legacy-map.json agrees with the registry")
    func legacyMap() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/legacy-map.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(!cases.isEmpty)
        for c in cases {
            let m = try #require(c.mapValue)
            let row = try #require(reg.byID[m["id"]?.stringValue ?? ""])
            #expect(row.legacy[m["client"]?.stringValue ?? ""] == m["key"]?.stringValue, "\(row.id)")
        }
    }

    @Test("migrate.cases.json")
    func migrate() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/migrate.cases.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(cases.count > 40)
        for c in cases {
            let m = try #require(c.mapValue)
            let name = m["name"]?.stringValue ?? "?"
            let store = try #require(LegacyStore(rawValue: m["store"]?.stringValue ?? ""))
            var existing: SettingsFile?
            if let e = m["existing"]?.mapValue {
                existing = SettingsFile(registry: e["registry"]?.intValue ?? 1, settings: e["settings"]?.mapValue ?? [:],
                                        unknown: e["unknown"]?.mapValue ?? [:], legacy: e["legacy"]?.mapValue ?? [:])
            }
            let r = SettingsMigrate.migrate(store: store, legacy: m["legacy"]?.mapValue ?? [:], existing: existing,
                                            legacyNewer: m["legacy_newer"]?.boolValue ?? false)
            let expect = try #require(m["expect"]?.mapValue)
            #expect(r.file.settings == expect["settings"]?.mapValue, "\(name): settings")
            #expect(r.file.unknown == expect["unknown"]?.mapValue, "\(name): unknown")
            #expect(r.file.legacy == expect["legacy"]?.mapValue, "\(name): legacy")
            let diags = (expect["diagnostics"]?.listValue ?? []).map {
                SettingsConflict(id: $0.mapValue?["id"]?.stringValue ?? "", winner: SettingsConflict.Winner(rawValue: $0.mapValue?["winner"]?.stringValue ?? "") ?? .legacy)
            }
            #expect(r.conflicts == diags, "\(name): diagnostics")
        }
    }

    @Test("settingsfile.cases.json: serialize, normalize, parse errors")
    func settingsFile() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/settingsfile.cases.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(cases.count > 15)
        for c in cases {
            let m = try #require(c.mapValue)
            let name = m["name"]?.stringValue ?? "?"
            switch m["kind"]?.stringValue {
            case "serialize":
                let i = m["input"]?.mapValue ?? [:]
                let f = SettingsFile(registry: i["registry"]?.intValue ?? 1, settings: i["settings"]?.mapValue ?? [:],
                                     unknown: i["unknown"]?.mapValue ?? [:], legacy: i["legacy"]?.mapValue ?? [:])
                let want = try SettingsSpecDir.text("vectors/settings/" + (m["expect_file"]?.stringValue ?? ""))
                #expect(try SettingsFileCodec.serialize(f) == want, "\(name)")
            case "normalize":
                let input = try SettingsSpecDir.text("vectors/settings/" + (m["input_file"]?.stringValue ?? ""))
                let want = try SettingsSpecDir.text("vectors/settings/" + (m["expect_file"]?.stringValue ?? ""))
                #expect((try? SettingsFileCodec.serialize(SettingsFileCodec.parse(input))) == want, "\(name)")
            case "parse-error":
                let input = try SettingsSpecDir.text("vectors/settings/" + (m["input_file"]?.stringValue ?? ""))
                #expect(throws: SettingsFileError.self, "\(name)") { try SettingsFileCodec.parse(input) }
            default:
                Issue.record("\(name): unknown kind")
            }
        }
    }

    @Test("precedence.cases.json")
    func precedence() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/precedence.cases.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(cases.count > 8)
        for c in cases {
            let m = try #require(c.mapValue)
            let name = m["name"]?.stringValue ?? "?"
            let row = try #require(reg.byID[m["id"]?.stringValue ?? ""])
            func layer(_ k: String) -> [String: SettingValue] { m[k].map { [row.id: $0] } ?? [:] }
            let r = SettingsPrecedence.resolve(row, device: layer("device"), account: layer("account"), book: layer("book"))
            let e = try #require(m["expect"]?.mapValue)
            #expect(r.value == e["value"], "\(name): value")
            #expect(r.source == e["source"]?.stringValue, "\(name): source")
            if let o = e["overridden"]?.mapValue {
                #expect(r.overridden == .init(source: o["source"]?.stringValue ?? "", value: o["value"] ?? .null), "\(name): overridden")
            } else {
                #expect(r.overridden == nil, "\(name): overridden")
            }
        }
    }
}

@Suite("Settings: S2 screen vectors", .enabled(if: SettingsSpecDir.url != nil))
struct SettingsScreenVectorTests {
    let reg = SettingsRegistry.shared

    @Test("search.cases.json")
    func search() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/search.cases.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(cases.count > 5)
        for c in cases {
            let m = try #require(c.mapValue)
            let got = SettingsUI.search(reg, query: m["query"]?.stringValue ?? "", lang: m["lang"]?.stringValue ?? "en",
                                        platform: m["platform"]?.stringValue ?? "")
            let want = (m["expect"]?.listValue ?? []).compactMap(\.stringValue)
            #expect(got == want, "\(m["name"]?.stringValue ?? "")")
        }
    }

    @Test("deeplink.cases.json")
    func deepLinks() throws {
        let doc = try SettingsSpecDir.json("vectors/settings/deeplink.cases.json")
        let cases = try #require(doc.mapValue?["cases"]?.listValue)
        #expect(cases.count > 30)
        for c in cases {
            let m = try #require(c.mapValue)
            let e = try #require(m["expect"]?.mapValue)
            let got = SettingsUI.resolveLink(reg, input: m["input"]?.stringValue ?? "", platform: m["platform"]?.stringValue ?? "")
            #expect(got.target.rawValue == e["target"]?.stringValue, "\(m["name"]?.stringValue ?? "")")
            #expect(got.section == e["section"]?.stringValue, "\(m["name"]?.stringValue ?? "")")
            #expect(got.id == e["id"]?.stringValue, "\(m["name"]?.stringValue ?? "")")
            #expect(got.notice == e["notice"]?.stringValue, "\(m["name"]?.stringValue ?? "")")
        }
    }
}
