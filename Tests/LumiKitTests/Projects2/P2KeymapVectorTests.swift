import Foundation
import Testing
@testable import LumiKit

/// The `projects2` context of `spec/vectors/keymap/keymap.cases.json`
/// (SPEC-KEYMAP §4.9) run against `P2ViewModel.resolve`, the same table
/// the view's key sink feeds (restricted to the view's own commands).
@MainActor
@Suite("Projects v2: keymap vectors (context projects2)", .enabled(if: SettingsSpecDir.url != nil))
struct P2KeymapVectorTests {
    static func argValue(_ v: JV) -> P2Arg? {
        if v.isStr { return .str(v.s.str) }
        if v.isNum { return .int(Int(v.n)) }
        if v.kind == .bool { return .bool(v.b) }
        return nil
    }

    @Test("every projects2 case resolves to its command")
    func cases() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/keymap/keymap.cases.json")
        let doc = try JV.parse(data: Data(contentsOf: url))
        let cases = (doc["cases"]?.arr ?? []).filter { ["projects2", "panel"].contains($0["context"]?.strOr("").str ?? "") }
        #expect(cases.count >= 100)
        var ran = 0
        for c in cases {
            let clients = (c["clients"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            if !clients.isEmpty, !clients.contains("apple") { continue }
            // Project-navigation cases (SPEC-NAVEGACAO-PROJETOS, `change: PNAV`) that
            // still list apple in `changes_for` are report-only until Apple's N1–N5.
            let changesFor = (c["changes_for"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            // The quiet note's keys (SPEC-QUADRO-VIVO §10.5, `change: NOTA`) likewise until Apple's M2.
            if ["PNAV", "NOTA"].contains(c["change"]?.strOr("").str ?? ""), changesFor.contains("apple") { continue }
            let id = c["id"]?.strOr("?").str ?? "?"
            let memory = MemoryProjectBackend(texts: [:], today: "2026-12-08")
            let vm = P2ViewModel(memory: memory, scope: "", config: P2Config())
            vm.view = P2ViewID(rawValue: c["state"]?["tab"]?.strOr("list").str ?? "list") ?? .list
            let keys = (c["keys"]?.arr ?? []).compactMap { $0.isStr ? $0.s.str : nil }
            let state = c["state"]
            let inPanel = c["context"]?.strOr("").str == "panel"
            vm.panelOpen = inPanel || (state?["panel"]?.kind == .bool && state?["panel"]?.b == true)
            vm.panelFocused = inPanel
            if let row = state?["row"], row.isStr { vm.keyRowOverride = row.s.str }
            if state?["composer"]?.b == true { vm.mode = .composer }
            var got: P2KeyResult?
            for k in keys { got = vm.resolve(k) }
            let want = c["expect"]
            let wantCmd = want?["command"]?.isStr == true ? want?["command"]?.s.str : nil
            #expect(got?.command == wantCmd, "\(id): \(got?.command ?? "nil") want \(wantCmd ?? "nil")")
            if let args = want?["args"], args.isObj {
                for kv in args.obj {
                    #expect(got?.args[kv.k.str] == Self.argValue(kv.v), "\(id): arg \(kv.k.str)")
                }
            }
            if wantCmd == "pending" { #expect(got?.pending == want?["pending"]?.strOr("").str, "\(id): pending") }
            ran += 1
        }
        #expect(ran >= 100)
    }
}
