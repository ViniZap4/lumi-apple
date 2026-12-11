import Foundation
import Testing
@testable import LumiKit

/// Shared vectors `spec/vectors/hover/lifecycle.cases.json` (SPEC-PARTE2
/// §4.1, LUMI-179): event sequences on one controller with a fake clock →
/// the one visible card and the controller state. Skipped when the spec
/// tree is absent.
@Suite("Hover card lifecycle — shared vectors (spec/vectors/hover)")
@MainActor
struct HoverLifecycleVectorTests {
    /// Timers on a fake clock that fire at their due time, in order.
    final class Clock: HoverTimers {
        final class H { var fire: (@MainActor () -> Void)?; var due: TimeInterval = 0; var seq = 0 }
        var pending: [H] = []
        var now: TimeInterval = 0
        private var seq = 0
        func schedule(_ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> AnyObject {
            let h = H(); h.fire = fire; h.due = now + seconds; seq += 1; h.seq = seq; pending.append(h); return h
        }
        func cancel(_ handle: AnyObject) { pending.removeAll { $0 === handle } }
        func advance(_ s: TimeInterval) {
            let end = now + s
            while let next = pending.filter({ $0.due <= end + 1e-9 }).min(by: { ($0.due, $0.seq) < ($1.due, $1.seq) }) {
                pending.removeAll { $0 === next }
                now = max(now, next.due)
                next.fire?()
            }
            now = end
        }
    }

    static func file() -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("spec"), repo.deletingLastPathComponent().appendingPathComponent("spec")]
        if let dir = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { dirs.insert(URL(fileURLWithPath: dir), at: 0) }
        for dir in dirs {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("vectors/hover/lifecycle.cases.json")) {
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    @Test("timing matches the vectors")
    func timing() throws {
        guard let f = Self.file() else { return }
        let t = try #require(f["timing"] as? [String: Any])
        #expect(Int((HoverPreview.delay * 1000).rounded()) == t["delay_ms"] as? Int)
        #expect(Int((HoverPreview.hideGrace * 1000).rounded()) == t["grace_ms"] as? Int)
        #expect(Int((HoverIntent<String>.handoff * 1000).rounded()) == t["handoff_ms"] as? Int)
        #expect(Int(HoverIntent<String>.scrollThreshold) == t["scroll_threshold_px"] as? Int)
    }

    @Test("every apple case ends with the card and state the vectors say")
    func cases() throws {
        guard let f = Self.file() else { return }
        let cases = try #require(f["cases"] as? [[String: Any]])
        #expect(cases.count >= 30)
        var ran = 0
        for c in cases {
            if let clients = c["clients"] as? [String], !clients.contains("apple") { continue }
            ran += 1
            let id = c["id"] as? String ?? "?"
            let clock = Clock()
            var shown: String?
            let intent = HoverIntent<String>(timers: clock, onShow: { shown = $0 }, onHide: { shown = nil })
            for e in c["events"] as? [[String: Any]] ?? [] {
                let link = e["link"] as? String
                switch e["ev"] as? String {
                case "enter": intent.enter(link ?? "", key: link ?? "")
                case "leave": intent.leave()
                case "enter_card": intent.cardEnter()
                case "leave_card": intent.cardLeave()
                case "wait": clock.advance(Double(e["ms"] as? Int ?? 0) / 1000)
                case "click", "navigate", "blur", "detach", "layer": intent.close()
                case "scroll":
                    if e["target"] as? String != "card" { intent.scrolled(CGFloat(e["dy"] as? Double ?? Double(e["dy"] as? Int ?? 0))) }
                case "key":
                    let key = e["key"] as? String ?? ""
                    switch HoverCardKeys.classify(key) {
                    case .toggle: intent.showNow(link ?? "", key: link ?? "")
                    case .card: break
                    case .follow, .close, .other: intent.close()
                    case .modifier: break
                    }
                default: Issue.record("\(id): unknown event \(e)")
                }
            }
            let want = c["expect"] as? [String: Any] ?? [:]
            let wantCard = want["card"] as? String
            #expect(shown == wantCard, "\(id): card \(shown ?? "nil")")
            #expect(intent.shownKey == wantCard, "\(id): shownKey \(intent.shownKey ?? "nil")")
            #expect(intent.state.rawValue == want["state"] as? String, "\(id): state \(intent.state)")
        }
        #expect(ran >= 30)
    }
}
