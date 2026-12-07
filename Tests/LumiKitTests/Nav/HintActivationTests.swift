import Testing
import Foundation
@testable import LumiKit

/// Hint mode is for interaction: choosing a label RUNS the target's
/// action (open the link, toggle the task, open the card), and `F` runs
/// the "elsewhere" one (SPEC-NAVEGACAO §3).
@Suite("Hint mode — selecting a label activates the target")
struct HintActivationTests {
    private final class Log { var fired: [String] = [] }

    /// Targets with recording actions, labelled like the overlay does.
    private func run(_ names: [String], typing keys: String, elsewhere: Bool = false) -> [String] {
        let log = Log()
        let labels = HintLabels.make(names.count)
        var picker = HintPicker(labels: labels)
        let actions = names.map { n in { log.fired.append(n) } }
        let alt = names.map { n in { log.fired.append(n + "+split") } }
        for ch in keys {
            switch picker.type(String(ch)) {
            case let .hit(i):
                if elsewhere { alt[i]() } else { actions[i]() }
                return log.fired
            case .cancelled: return log.fired
            case .pending: continue
            }
        }
        return log.fired
    }

    @Test("the first label opens the first target (a link), the second toggles a task, the third opens a card")
    func singleLetters() {
        let names = ["link:[[Nota]]", "task:[ ] comprar", "card:LUMI-3"]
        let labels = HintLabels.make(3)
        #expect(run(names, typing: labels[0]) == ["link:[[Nota]]"])
        #expect(run(names, typing: labels[1]) == ["task:[ ] comprar"])
        #expect(run(names, typing: labels[2]) == ["card:LUMI-3"])
    }

    @Test("F runs the split action of the chosen target")
    func splitAction() {
        let labels = HintLabels.make(2)
        #expect(run(["a", "b"], typing: labels[1], elsewhere: true) == ["b+split"])
    }

    @Test("two-letter labels need both letters; a stray key cancels without firing")
    func twoLetters() {
        let names = (0..<30).map { "t\($0)" }
        let labels = HintLabels.make(30)
        let two = try! #require(labels.firstIndex { $0.count == 2 })
        #expect(run(names, typing: String(labels[two].first!)) == [])
        #expect(run(names, typing: labels[two]) == ["t\(two)"])
        #expect(run(names, typing: "1") == [])
        #expect(run(names, typing: "z") == [])
    }

    @Test("backspace walks back; at the start it closes")
    func backspace() {
        var p = HintPicker(labels: HintLabels.make(30))
        let first = String(p.labels.last!.first!)
        let out = p.type(first)
        #expect(out == .pending)
        let back = p.backspace()
        #expect(back)
        #expect(p.typed.isEmpty)
        let closed = p.backspace()
        #expect(!closed)
    }
}
