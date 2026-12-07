import Foundation
import Testing
@testable import LumiKit

/// `spec/vectors/nav/history.cases.json` (SPEC-NAVEGACAO §1) against
/// `NavHistory`, plus the pieces the vectors do not pin.
@Suite("Navigation history")
struct NavHistoryTests {
    private struct Runner {
        var panes: [String: NavHistory] = ["main": NavHistory()]
        var active = "main"
        var notice: String?
        var edge: String?

        mutating func run(_ op: [String: Any]) {
            let kind = op["op"] as? String ?? ""
            switch kind {
            case "push":
                let title = op["title"] as? String ?? "?"
                var e = NavEntry(target: title, title: title, mode: op["mode"] as? String ?? "reader",
                                 scroll: op["scroll"] as? Double ?? 0)
                e.book = nil
                panes[active]?.push(e)
            case "back", "forward":
                let move = kind == "back" ? panes[active]!.back() : panes[active]!.forward()
                if case let .edge(start) = move { edge = start ? "start" : "end" }
                if panes[active]!.skippedStale { notice = "stale" }
            case "set_mode": panes[active]?.setMode(op["mode"] as? String ?? "")
            case "mark_stale": panes[active]?.markStale(title: op["title"] as? String ?? "")
            case "split":
                panes[op["into"] as? String ?? "pane2"] = panes[active]!.forkedForSplit()
            case "in": active = op["pane"] as? String ?? "main"
            case "restore_layout":
                panes = [:]
                for (k, v) in (op["panes"] as? [String: String]) ?? [:] {
                    panes[k] = NavHistory(restoring: NavEntry(target: v, title: v))
                    active = k
                }
            default: Issue.record("unknown op \(kind)")
            }
        }
    }

    @Test("every history vector")
    func vectors() throws {
        let url = try #require(SettingsSpecDir.url).appendingPathComponent("vectors/nav/history.cases.json")
        let doc = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(doc["limit"] as? Int == NavHistory.limit)
        let cases = try #require(doc["cases"] as? [[String: Any]])
        #expect(cases.count >= 12)
        for c in cases {
            let id = c["id"] as? String ?? "?"
            var r = Runner()
            for op in (c["ops"] as? [[String: Any]]) ?? [] { r.run(op) }
            let want = c["expect"] as? [String: Any] ?? [:]
            let h = r.panes[r.active]!
            if let v = want["current"] as? String { #expect(h.current?.title == v, "\(id) current") }
            if let v = want["back"] as? Int { #expect(h.backCount == v, "\(id) back") }
            if let v = want["forward"] as? Int { #expect(h.forwardCount == v, "\(id) forward") }
            if let v = want["titles"] as? [String] { #expect(h.titles == v, "\(id) titles") }
            if let v = want["scroll"] as? Double { #expect(h.current?.scroll == v, "\(id) scroll") }
            if let v = want["mode"] as? String { #expect(h.current?.mode == v, "\(id) mode") }
            if let v = want["length"] as? Int { #expect(h.entries.count == v, "\(id) length") }
            if let v = want["first"] as? String { #expect(h.entries.first?.title == v, "\(id) first") }
            if let v = want["edge"] as? String { #expect(r.edge == v, "\(id) edge") }
            if let v = want["notice"] as? String { #expect(r.notice == v, "\(id) notice") }
            if let v = want["pane"] as? String { #expect(r.active == v, "\(id) pane") }
            if let v = want["other_pane_current"] as? String {
                let other = r.panes.first { $0.key != r.active }?.value
                #expect(other?.current?.title == v, "\(id) other")
            }
        }
    }

    @Test("jump, list and sign-out drop")
    func extras() {
        var h = NavHistory()
        for t in ["A", "B", "C"] { h.push(NavEntry(book: t == "B" ? "x" : "y", target: t)) }
        #expect(h.listing.first?.entry.target == "C")
        #expect(h.jump(to: 0)?.target == "A")
        #expect(h.forwardCount == 2)
        h.drop(book: "x")
        #expect(h.titles == ["A", "C"])
        #expect(h.current?.target == "A")
    }
}
