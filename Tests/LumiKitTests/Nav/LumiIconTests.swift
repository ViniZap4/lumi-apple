import Foundation
import Testing
@testable import LumiKit

/// `spec/vectors/icons/icons.json` (SPEC-NAVEGACAO §6): the registry
/// covers exactly the ids, with the same SF Symbols and extension map.
@Suite("Per-type icons")
struct LumiIconTests {
    private func doc() throws -> [String: Any] {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/icons/icons.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test("ids and SF Symbols match the vector")
    func ids() throws {
        let icons = try #require(doc()["icons"] as? [[String: Any]])
        // SPEC-CORES-TIPOS §12 A1 adds the new issue ids and the folder
        // variants (kindstyle/kinds.json); icons.json may lag behind.
        let ids = Set(icons.compactMap { $0["id"] as? String })
        let ct = Set(["issue.hotfix", "issue.test", "issue.docs"]).union(KindStyle.folderIcons.subtracting(["folder"]))
        #expect(ids.union(ct) == Set(LumiIcon.allCases.map(\.rawValue)))
        for i in icons {
            let id = i["id"] as? String ?? ""
            let icon = try #require(LumiIcon(rawValue: id), "no icon \(id)")
            #expect(icon.symbolName == i["sf"] as? String, "\(id) symbol")
            #expect(!icon.label.isEmpty && icon.label != "nav.icon.\(id)", "\(id) label")
        }
    }

    @Test("extensions map to attachment kinds")
    func extensions() throws {
        let d = try doc()
        let map = try #require(d["attachment_extensions"] as? [String: [String]])
        for (kind, exts) in map {
            for e in exts {
                #expect(LumiIcon.attachment(forExtension: e).rawValue == "attachment.\(kind)", "\(e)")
                #expect(LumiIcon.attachment(forExtension: e.uppercased()).rawValue == "attachment.\(kind)", "\(e) upper")
            }
        }
        #expect(LumiIcon.attachment(forExtension: "xyz").rawValue == d["attachment_default"] as? String)
    }

    @Test("paths and issue types")
    func paths() {
        #expect(LumiIcon.forPath("a/b.canvas") == .canvas)
        #expect(LumiIcon.forPath("a.md") == .note)
        #expect(LumiIcon.forPath("Modelos/x.md") == .noteTemplate)
        #expect(LumiIcon.forPath("Diario/2026.md", dailyFolder: "Diario") == .noteDaily)
        #expect(LumiIcon.forPath("pic.PNG") == .attachmentImage)
        #expect(LumiIcon.forPath("k.md", text: "---\nkanban-plugin: board\n---\n") == .board)
        #expect(LumiIcon.forPath("t.md", text: "---\nlumi-view: table\n---\nx") == .viewTable)
        #expect(LumiIcon.issue(type: "bug") == .issueBug)
    }

    @Test("projects v2 notes get their own icon from the frontmatter head")
    func projectsV2() {
        func icon(_ fm: String) -> LumiIcon { LumiIcon.forPath("Issues/2026/12/x.md", text: "---\n\(fm)\n---\n# x") }
        #expect(icon("lumi: project\nowner: v") == .project)
        #expect(icon("lumi: project\nscope: all") == .projectOverview)
        #expect(icon("key: LUMI-1\nlumi: issue\ntype: bug\nprojects:\n  - \"[[a]]\"") == .issueBug)
        #expect(icon("lumi: issue\ntype: \"epic\"") == .issueEpic)
        #expect(icon("lumi: issue\ntype: nope") == .issueUnknown)
        #expect(icon("lumi: issue") == .issueUnknown)
        #expect(icon("lumi: cycle\nstart: 2026-12-01") == .cycle)
        #expect(icon("lumi: release\nstatus: released") == .release)
        #expect(icon("title: plain") == .note)
        // A head read cut inside the frontmatter still resolves.
        #expect(LumiIcon.forPath("a.md", text: "---\nlumi: issue\ntype: task\nproje") == .issueTask)
        // Nested keys never count as top-level ones.
        #expect(LumiIcon.forPath("a.md", text: "---\nmeta:\n  lumi: cycle\n---\n") == .note)
        #expect(LumiIcon.issue(type: "weird") == .issueUnknown)
    }
}

@Suite("Hint labels (vectors)")
struct HintLabelVectorTests {
    @Test("labels.json")
    func labels() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/hints/labels.json")
        let doc = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(String(HintLabels.alphabet) == doc["alphabet"] as? String)
        #expect(HintLabels.maxTargets == doc["max"] as? Int)
        for c in try #require(doc["cases"] as? [[String: Any]]) {
            let n = c["n"] as? Int ?? 0
            #expect(HintLabels.make(n) == c["labels"] as? [String], "n=\(n)")
            let labels = HintLabels.make(n)
            #expect(!labels.contains { a in labels.contains { b in a != b && b.hasPrefix(a) } }, "prefix-free n=\(n)")
        }
        #expect(HintLabels.make(500).count == 196)
    }
}
