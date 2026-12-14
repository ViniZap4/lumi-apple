import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/projnav` for wave N1 (SPEC-NAVEGACAO-PROJETOS
/// §2, §5, §6.3; Go reference `go/projnav`): views.json (all sections),
/// history.json and jump.json `keys`. Read from `$LUMI_SPEC_DIR`, this
/// repo's `spec/` or the umbrella's; skipped cleanly when none has them.
@Suite("Project navigation — shared vectors (spec/vectors/projnav)")
struct ProjNavVectorTests {
    static func file(_ name: String) -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { dirs.insert(URL(fileURLWithPath: dir), at: 0) }
        for dir in dirs {
            let url = dir.appendingPathComponent("vectors/projnav/" + name)
            if let data = try? Data(contentsOf: url), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return nil
    }

    static func cases(_ obj: [String: Any]?, _ section: String) -> [[String: Any]] { obj?[section] as? [[String: Any]] ?? [] }

    @Test("views: registry, default, step, parse and the shared cursor")
    func views() throws {
        guard let v = Self.file("views.json") else { return }
        let registry = Self.cases(v, "registry")
        #expect(registry.count == 6)
        for c in registry {
            let d = try #require(c["digit"] as? Int)
            let view = try #require(P2ViewID.byDigit(d))
            #expect(view.rawValue == c["id"] as? String)
            #expect(view.digit == d)
        }
        #expect(P2ViewID.byDigit(0) == nil && P2ViewID.byDigit(7) == nil)
        for c in Self.cases(v, "default") {
            #expect(P2ViewID.defaultView(overview: c["overview"] as? Bool ?? false).rawValue == c["expect"] as? String)
        }
        for c in Self.cases(v, "step") {
            let got = P2ViewID.step(c["from"] as? String ?? "", by: c["by"] as? Int ?? 0)
            #expect(got.rawValue == c["expect"] as? String, "\(c)")
        }
        for c in Self.cases(v, "parse") {
            let got = P2ViewID.parse(c["view"] as? String ?? "", display: c["display"] as? String ?? "")
            #expect(got?.rawValue == c["expect"] as? String, "\(c)")
        }
        let cursor = Self.cases(v, "cursor")
        #expect(cursor.count >= 8)
        for c in cursor {
            let view = try #require(P2ViewID(rawValue: c["view"] as? String ?? ""))
            let got = view.cursor(shared: c["shared"] as? String ?? "", visible: c["visible"] as? [String] ?? [],
                                  ancestors: c["ancestors"] as? [String] ?? [])
            #expect(got == c["expect"] as? String, "\(c["name"] ?? "?")")
        }
    }

    /// The pane history a project writes, through the production calls:
    /// a navigation is `NavHistory.push` (the panel closes), a project
    /// entry's state is `setProject` (open: explicit, else remembered, else
    /// the default view; a view / lens / filter / cursor change updates
    /// it, D2), `back` / `forward` move and never reopen the panel.
    @Test("history: a view change updates the entry, navigations push and close the panel")
    func history() throws {
        guard let h = Self.file("history.json") else { return }
        let cases = Self.cases(h, "cases")
        #expect(cases.count >= 21)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            var hist = NavHistory()
            var kinds: [String: String] = [:]
            var panel = false
            var edge = ""
            func isView() -> Bool { hist.current?.project != nil }
            for op in c["ops"] as? [[String: Any]] ?? [] {
                let o = op["op"] as? String ?? "", target = op["target"] as? String ?? ""
                let view = op["view"] as? String ?? "", value = op["value"] as? String ?? ""
                edge = ""
                switch o {
                case "open_project", "overview":
                    if hist.current?.target == target, isView() {
                        // the shown project: a view change (Space P k)
                        if var s = hist.current?.project, !view.isEmpty { s.view = view; hist.setProject(s) }
                        continue
                    }
                    let remembered = op["remembered"] as? String ?? ""
                    let v = !view.isEmpty ? view : !remembered.isEmpty ? remembered
                        : P2ViewID.defaultView(overview: o == "overview").rawValue
                    hist.push(NavEntry(target: target))
                    hist.setProject(ProjectNavState(view: v))
                    kinds[target] = o == "overview" ? "overview" : "project"
                    panel = false
                case "open_issue", "open_note":
                    if hist.current?.target != target { panel = false }
                    hist.push(NavEntry(target: target))
                    kinds[target] = String(o.dropFirst("open_".count))
                case "view", "lens", "filter", "group", "cursor", "cycle":
                    guard var s = hist.current?.project else { continue }
                    switch o {
                    case "view": s.view = view
                    case "lens": s.lens = value
                    case "filter": s.filter = value
                    case "group": s.group = value
                    case "cursor": s.cursor = value
                    default: s.cycle = value
                    }
                    hist.setProject(s)
                case "panel_open": panel = isView()
                case "panel_close": panel = false
                case "back", "forward":
                    switch o == "back" ? hist.back() : hist.forward() {
                    case .moved: panel = false
                    case let .edge(start): edge = start ? "start" : "end"
                    }
                default: break
                }
            }
            let want = try #require(c["expect"] as? [String: Any])
            let wantEntries = want["entries"] as? [[String: Any]] ?? []
            #expect(hist.entries.count == wantEntries.count, "\(name): count")
            for (e, w) in zip(hist.entries, wantEntries) {
                #expect(e.target == w["target"] as? String && kinds[e.target] == w["kind"] as? String, "\(name): \(e.target)")
                let s = e.project
                #expect((s?.view ?? "") == (w["view"] as? String ?? ""), "\(name): view")
                #expect((s?.lens ?? "") == (w["lens"] as? String ?? ""), "\(name): lens")
                #expect((s?.filter ?? "") == (w["filter"] as? String ?? ""), "\(name): filter")
                #expect((s?.group ?? "") == (w["group"] as? String ?? ""), "\(name): group")
                #expect((s?.cursor ?? "") == (w["cursor"] as? String ?? ""), "\(name): cursor")
                #expect((s?.cycle ?? "") == (w["cycle"] as? String ?? ""), "\(name): cycle")
            }
            #expect(hist.index == want["at"] as? Int, "\(name): at")
            #expect(panel == want["panel"] as? Bool, "\(name): panel")
            #expect(edge == (want["edge"] as? String ?? ""), "\(name): edge")
        }
    }

    /// The `g`-digits machine as `P2Keymap` runs it (it feeds `ProjNavGoto`).
    @MainActor
    @Test("jump keys through the view's keymap")
    func gotoThroughKeymap() throws {
        guard let j = Self.file("jump.json") else { return }
        for c in Self.cases(j, "keys") {
            let keys = c["keys"] as? [String] ?? []
            guard keys.first == "g", let want = c["expect"] as? [String: Any] else { continue }
            let km = P2Keymap()
            var res: P2KeyResult?
            var consumed = 0
            for k in keys {
                res = km.feed(k, tab: .list, ownedOnly: true)
                consumed += 1
                if let r = res, r.command != "pending" { break }
            }
            switch want["result"] as? String ?? "" {
            case "pending": #expect(res?.command == "pending" && km.pending == want["text"] as? String, "\(keys)")
            case "goto":
                #expect(res?.command == "cycle.goto" && res?.args["n"] == .int(want["n"] as? Int ?? -1), "\(keys)")
            case "cancel": #expect(res?.command == "noop", "\(keys)")
            default: break   // drop / other: the key is handled alone (the keymap vectors check it)
            }
        }
    }

    @Test("jump keys: the g-digits machine")
    func gotoKeys() throws {
        guard let j = Self.file("jump.json") else { return }
        let cases = Self.cases(j, "keys")
        #expect(cases.count >= 18)
        for c in cases {
            let keys = c["keys"] as? [String] ?? []
            let want = try #require(c["expect"] as? [String: Any])
            let rest = want["rest"] as? [String] ?? []
            let expected: ProjNavGoto = switch want["result"] as? String ?? "" {
            case "pending": .pending(want["text"] as? String ?? "")
            case "goto": .goto(want["n"] as? Int ?? 0, rest: rest)
            case "cancel": .cancel(rest: rest)
            case "drop": .drop(rest: rest)
            default: .other
            }
            #expect(ProjNavGoto.keys(keys) == expected, "\(keys)")
        }
    }
}
