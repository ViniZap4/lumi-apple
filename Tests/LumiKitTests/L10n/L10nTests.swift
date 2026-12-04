import Foundation
import Testing
@testable import LumiKit

/// i18n (pt-BR + en): locale resolution, catalog parity, and that every
/// `L("…")` key the sources use exists in both languages.
@Suite struct L10nTests {
    // MARK: Resolution

    @Test func autoFollowsSystem() {
        #expect(L10n.resolve(.auto, preferredLanguages: ["pt-BR"], runningTests: false) == .ptBR)
        #expect(L10n.resolve(.auto, preferredLanguages: ["pt-PT", "en"], runningTests: false) == .ptBR)
        #expect(L10n.resolve(.auto, preferredLanguages: ["en-US"], runningTests: false) == .en)
        #expect(L10n.resolve(.auto, preferredLanguages: ["es-MX", "pt-BR"], runningTests: false) == .en)
        #expect(L10n.resolve(.auto, preferredLanguages: [], runningTests: false) == .en)
    }

    @Test func explicitSettingWins() {
        #expect(L10n.resolve(.ptBR, preferredLanguages: ["en-US"], runningTests: false) == .ptBR)
        #expect(L10n.resolve(.en, preferredLanguages: ["pt-BR"], runningTests: false) == .en)
        #expect(L10n.resolve(.en, preferredLanguages: ["pt-BR"], runningTests: true) == .en)
    }

    @Test func testsArePinnedToPortuguese() {
        #expect(L10n.isRunningTests)
        #expect(L10n.resolve(.auto, preferredLanguages: ["en-US"]) == .ptBR)
        #expect(L10n.current == .ptBR)
    }

    @Test func parsesPersistedValues() {
        #expect(LumiLanguage.parse(nil) == .auto)
        #expect(LumiLanguage.parse("") == .auto)
        #expect(LumiLanguage.parse("auto") == .auto)
        #expect(LumiLanguage.parse("pt-BR") == .ptBR)
        #expect(LumiLanguage.parse("en") == .en)
        #expect(LumiLanguage.parse("fr") == .auto)
        #expect(LumiLanguage.allCases.map(\.rawValue) == ["auto", "pt-BR", "en"])
    }

    @Test func localeFollowsLanguage() {
        #expect(L10n.locale(for: .ptBR).language.languageCode?.identifier == "pt")
        #expect(L10n.locale(for: .en).language.languageCode?.identifier == "en")
    }

    // MARK: Lookup

    @Test func looksUpBothLanguages() {
        #expect(L("settings.language.auto") == "Automático")
        L10n.$override.withValue(.en) {
            #expect(L("settings.language.auto") == "Automatic")
            #expect(LumiLanguage.auto.label == "Automatic")
        }
        #expect(L10n.tr("settings.language.auto", language: .en) == "Automatic")
    }

    @Test func portugueseZeroReadsPlural() {
        #expect(BooksShelf.notes(0) == "0 notas")
        #expect(L("books.count.notes", 0) == "0 notas")
        #expect(L("books.count.notes", 1) == "1 nota")
        #expect(L("books.count.notes", 2) == "2 notas")
        L10n.$override.withValue(.en) {
            #expect(L("books.count.notes", 0) == "0 notes")
            #expect(L("books.count.notes", 1) == "1 note")
        }
    }

    @Test func opErrorsFollowLanguage() {
        let e = OpError(code: "not_found")
        #expect(e.localizedMessage == "Nota não encontrada.")
        L10n.$override.withValue(.en) {
            #expect(e.localizedMessage == "Note not found.")
            #expect(OpError(code: "weird_new_code").localizedMessage == "Internal error.")
            #expect(LinkSkip(note: "a", line: 1, text: "[[x]]", reason: "missing").reasonPT == "missing note")
        }
    }

    @Test func missingKeyFallsBackToKey() {
        #expect(L("settings.no.such.key") == "settings.no.such.key")
    }

    @Test func relativeDatesFollowLanguage() {
        let past = Date().addingTimeInterval(-120)
        let pt = L10n.$override.withValue(.ptBR) { L10n.relative(past) }
        let en = L10n.$override.withValue(.en) { L10n.relative(past) }
        #expect(pt.contains("há") || pt.contains("min"))
        #expect(en.contains("ago"))
    }

    // MARK: Catalog parity

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let resources = root.appendingPathComponent("Sources/LumiKit/Resources")

    struct Entry { let table: String; let key: String; let values: [String: [String: String]] }

    static func catalog() throws -> [Entry] {
        let files = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xcstrings" }
        var out: [Entry] = []
        for f in files {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as! [String: Any]
            let strings = json["strings"] as? [String: Any] ?? [:]
            for (key, raw) in strings {
                let locs = (raw as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
                var values: [String: [String: String]] = [:]
                for (lang, l) in locs {
                    let l = l as? [String: Any] ?? [:]
                    if let unit = l["stringUnit"] as? [String: Any] {
                        values[lang] = ["": unit["value"] as? String ?? ""]
                    } else if let plural = (l["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                        var forms: [String: String] = [:]
                        for (form, u) in plural {
                            forms[form] = ((u as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
                        }
                        values[lang] = forms
                    }
                }
                out.append(Entry(table: f.deletingPathExtension().lastPathComponent, key: key, values: values))
            }
        }
        return out
    }

    /// `%@`, `%lld`, `%1$@`… in order of position.
    static func specifiers(_ s: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "%(\\d+\\$)?(l{0,2}[dui]|@|f|\\.\\d+f)")
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range).replacingOccurrences(of: #"\d+\$"#, with: "", options: .regularExpression)
        }.sorted()
    }

    @Test func everyKeyInBothLanguagesNoEmptyValues() throws {
        let entries = try Self.catalog()
        #expect(!entries.isEmpty)
        for e in entries {
            #expect(e.key.hasPrefix(e.table + "."), "\(e.key) lives in \(e.table).xcstrings")
            for lang in ["pt-BR", "en"] {
                let v = e.values[lang]
                #expect(v != nil, "\(e.key): no \(lang)")
                for (form, s) in v ?? [:] {
                    #expect(!s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(e.key) [\(lang) \(form)] is empty")
                }
                if let v, v.count > 1 || v[""] == nil {
                    #expect(v["other"] != nil, "\(e.key) [\(lang)]: plural without 'other'")
                }
            }
            // Same placeholders in both languages (plural forms may drop the
            // count, so compare the 'other' form).
            let pt = e.values["pt-BR"].flatMap { $0[""] ?? $0["other"] } ?? ""
            let en = e.values["en"].flatMap { $0[""] ?? $0["other"] } ?? ""
            #expect(Self.specifiers(pt) == Self.specifiers(en), "\(e.key): placeholders differ (\(pt) / \(en))")
        }
    }

    @Test func everyCatalogKeyResolvesAtRuntime() throws {
        for e in try Self.catalog() {
            #expect(L10n.has(e.key, in: .ptBR), "\(e.key) missing from the pt-BR bundle")
            #expect(L10n.has(e.key, in: .en), "\(e.key) missing from the en bundle")
        }
    }

    /// Every literal key passed to `L("…")` in Sources/ and App/ exists.
    @Test func everyUsedKeyIsInTheCatalog() throws {
        let known = Set(try Self.catalog().map(\.key))
        let re = try NSRegularExpression(pattern: #"\bL\("([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)+)""#)
        var missing: [String] = []
        for dir in ["Sources", "App/Sources"] {
            let base = Self.root.appendingPathComponent(dir)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                let ns = text as NSString
                for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: m.range(at: 1))
                    if !known.contains(key) { missing.append("\(url.lastPathComponent): \(key)") }
                }
            }
        }
        #expect(missing.isEmpty, "keys not in any catalog: \(missing.sorted().joined(separator: ", "))")
    }
}
