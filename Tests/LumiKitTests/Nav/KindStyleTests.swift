import Foundation
import Testing
@testable import LumiKit

/// `spec/vectors/kindstyle` (SPEC-CORES-TIPOS): every case through the
/// Swift port.
@Suite("Kind styles: shared vectors", .enabled(if: SettingsSpecDir.url != nil))
struct KindStyleTests {
    private func load(_ name: String) throws -> [String: Any] {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/kindstyle/\(name)")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func meta(_ v: Any?) -> KindStyle.Meta? {
        guard let m = v as? [String: Any] else { return nil }
        return KindStyle.Meta(lumi: m["lumi"] as? String, type: m["type"] as? String, scope: m["scope"] as? String,
                              lumiView: m["lumi-view"] as? String, kanbanPlugin: m["kanban-plugin"] as? String,
                              overview: m["overview"] as? Bool ?? false)
    }

    private func types(_ v: Any?) -> [P2Type]? {
        guard let a = v as? [[String: Any]] else { return nil }
        return a.map {
            P2Type(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", level: $0["level"] as? Int ?? 2,
                   isDefault: $0["default"] as? Bool ?? false, icon: $0["icon"] as? String ?? "", tone: $0["tone"] as? String ?? "")
        }
    }

    private func folders(_ v: Any?) -> [KindStyle.FolderEntry] {
        (v as? [[String: Any]] ?? []).map {
            KindStyle.FolderEntry(path: $0["path"] as? String ?? "", tone: $0["tone"] as? String, icon: $0["icon"] as? String,
                                  inherit: $0["inherit"] as? Bool)
        }
    }

    private func book(_ v: Any?) -> KindStyle.Book {
        let b = v as? [String: Any] ?? [:]
        return KindStyle.Book(templatesFolder: b["templates_folder"] as? String ?? "Modelos", dailyFolder: b["daily_folder"] as? String,
                              issueTypes: types(b["issue_types"]), folders: folders(b["folders"]))
    }

    @Test("tones: vocabulary and grammar")
    func tones() throws {
        let d = try load("tones.json")
        let names = try #require(d["tones"] as? [[String: Any]]).compactMap { $0["tone"] as? String }
        #expect(names == KindStyle.tones)
        for c in try #require(d["validate"] as? [[String: Any]]) {
            let v = c["v"] as? String ?? ""
            #expect(KindStyle.validTone(v) == (c["ok"] as? Bool), "\(v)")
        }
    }

    @Test("kinds: the table matches LumiIcon")
    func kinds() throws {
        let d = try load("kinds.json")
        for k in try #require(d["kinds"] as? [[String: Any]]) {
            let id = k["icon"] as? String ?? ""
            let icon = try #require(LumiIcon(rawValue: id), "no icon \(id)")
            #expect(icon.symbolName == k["sf"] as? String, "\(id) sf")
            #expect(icon.tone == k["tone"] as? String, "\(id) tone")
        }
        for k in try #require(d["issue_types"] as? [[String: Any]]) {
            let icon = try #require(LumiIcon(rawValue: k["icon"] as? String ?? ""))
            #expect(icon.tone == k["tone"] as? String, "\(icon) tone")
        }
        for k in (d["new_icons"] as? [[String: Any]] ?? []) + (d["folder_icons"] as? [[String: Any]] ?? []) {
            let id = k["id"] as? String ?? ""
            let icon = try #require(LumiIcon(rawValue: id), "no icon \(id)")
            #expect(icon.symbolName == k["sf"] as? String, "\(id) sf")
            #expect(icon.label != "nav.icon.\(id)", "\(id) label")
        }
    }

    @Test("kindOf over resolve.cases.json")
    func resolve() throws {
        for c in try #require(load("resolve.cases.json")["cases"] as? [[String: Any]]) {
            let item = c["item"] as? [String: Any] ?? [:]
            let e = c["expect"] as? [String: Any] ?? [:]
            let r = KindStyle.kindOf(path: item["path"] as? String ?? "", isDir: item["is_dir"] as? Bool ?? false,
                                     meta: meta(item["meta"]), book: book(c["book"]))
            let want = KindStyle.Result(kind: e["kind"] as? String ?? "", type: e["type"] as? String, icon: e["icon"] as? String ?? "",
                                        tone: e["tone"] as? String ?? "", unregistered: e["unregistered"] as? Bool ?? false)
            var got = r
            if got.kind != "issue" { got.type = nil }
            #expect(got == want, "\(c["name"] ?? "")")
        }
    }

    @Test("issueStyle, folderStyle, validate and rewrite over tone.cases.json")
    func tone() throws {
        let d = try load("tone.cases.json")
        for c in try #require(d["issue"] as? [[String: Any]]) {
            let e = c["expect"] as? [String: Any] ?? [:]
            let s = KindStyle.issueStyle(type: c["type"] as? String ?? "", registry: types(c["registry"]))
            #expect(s.icon == e["icon"] as? String && s.tone == e["tone"] as? String
                    && s.unregistered == (e["unregistered"] as? Bool ?? false), "\(c["name"] ?? "")")
        }
        for c in try #require(d["folder"] as? [[String: Any]]) {
            let e = c["expect"] as? [String: Any] ?? [:]
            let s = KindStyle.folderStyle(path: c["path"] as? String ?? "", folders: folders(c["folders"]))
            #expect(s.icon == e["icon"] as? String && s.tone == e["tone"] as? String, "\(c["name"] ?? "")")
        }
        for c in try #require(d["validate_folders"] as? [[String: Any]]) {
            let err = KindStyle.validateFolders(c["folders"] as? [[String: Any]] ?? [])
            #expect((err == nil) == (c["ok"] as? Bool), "\(c["name"] ?? ""): \(err ?? "ok")")
        }
        for c in try #require(d["rewrite"] as? [[String: Any]]) {
            let got = KindStyle.rewrite(folders(c["folders"]), from: c["from"] as? String ?? "", to: c["to"] as? String)
            #expect(got == folders(c["expect"]), "\(c["name"] ?? "")")
        }
    }

    @Test("linkIcon over linkicon.cases.json")
    func linkIcon() throws {
        let d = try load("linkicon.cases.json")
        let b = d["book"] as? [String: Any] ?? [:]
        let kb = book(b)
        var files: [String: [String: Any]] = [:]
        for f in b["files"] as? [[String: Any]] ?? [] { files[f["path"] as? String ?? ""] = f }
        for c in try #require(d["cases"] as? [[String: Any]]) {
            let l = c["link"] as? [String: Any] ?? [:]
            let link = KindStyle.Link(form: l["t"] as? String == "link" ? .link : .wikilink, href: l["href"] as? String ?? "",
                                      target: l["target"] as? String ?? "", embed: l["embed"] as? Bool ?? false,
                                      inCode: l["in_code"] as? Bool ?? false, imageOnly: l["image_only"] as? Bool ?? false)
            var res: KindStyle.Resolution?
            if let r = c["resolution"] as? [String: Any] {
                let p = r["path"] as? String ?? ""
                let f = files[p]
                res = KindStyle.Resolution(path: p, isDir: f?["is_dir"] as? Bool ?? false, meta: meta(f?["meta"]),
                                           ambiguous: r["ambiguous"] as? Bool ?? false, kindKnown: r["kind_known"] as? Bool ?? true)
            }
            let s = c["settings"] as? [String: Any] ?? [:]
            let got = KindStyle.linkIcon(link, from: c["from"] as? String ?? "", resolution: res, book: kb,
                                         linkKindIcons: s["link_kind_icons"] as? Bool ?? true, kindTones: s["kind_tones"] as? Bool ?? true)
            if let e = c["expect"] as? [String: Any] {
                let want = KindStyle.LinkIcon(icon: e["icon"] as? String ?? "", tone: e["tone"] as? String ?? "",
                                              style: .init(rawValue: e["style"] as? String ?? "") ?? .normal, dash: e["dash"] as? Bool ?? false)
                #expect(got == want, "\(c["name"] ?? "")")
            } else {
                #expect(got == nil, "\(c["name"] ?? "")")
            }
        }
    }
}
