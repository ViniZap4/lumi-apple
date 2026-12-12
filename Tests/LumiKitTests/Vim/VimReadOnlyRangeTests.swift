import Foundation
import Testing
@testable import LumiKit

/// Live folds the comments section (SPEC-QUADRO-VIVO §10.5) as a range
/// the vim engine must never change (its ops edit it): an operator that
/// reaches into it stops before it, a change starting inside it is refused.
@Suite("Vim: the read-only comments range")
struct VimReadOnlyRangeTests {
    static let note = "Corpo.\nSegunda linha.\n\n## Comentários\n\n> [!comment] @ana · 2026-12-07 21:02 ^c1\n> Oi."

    /// The tail section with the line break before it, as Live reports it.
    static var hidden: NSRange {
        let ns = note as NSString
        let h = ns.range(of: "## Comentários").location
        return NSRange(location: h - 1, length: ns.length - (h - 1))
    }

    static func run(_ keys: [VimInput], cursor: Int = 0, text: String = note, readOnly: NSRange? = hidden) -> TextBuffer {
        var state = VimState.initial
        var b = TextBuffer(text: text, cursor: cursor)
        for k in keys {
            b.readOnly = readOnly
            b.edits = []
            let r = VimEngine.handle(k, state: state, buffer: b)
            state = r.state
            b = r.buffer
        }
        return b
    }

    static func chars(_ s: String) -> [VimInput] { s.map { .character($0) } }

    @Test("dG from the first line deletes up to the comments section, never into it")
    func dG() {
        let b = Self.run(Self.chars("dG"))
        #expect(b.text.hasSuffix("## Comentários\n\n> [!comment] @ana · 2026-12-07 21:02 ^c1\n> Oi."))
        #expect(!b.text.contains("Corpo."))
        // the edit logged is the clamped one
        #expect(b.edits.allSatisfy { $0.location + $0.length <= Self.hidden.location })
        // without the range dG takes everything (the guard is the difference)
        #expect(Self.run(Self.chars("dG"), readOnly: nil).text.isEmpty)
    }

    @Test("a change starting inside the range is refused; one before it shifts it")
    func refuse() {
        let ns = Self.note as NSString
        let inside = ns.range(of: "Oi.").location
        // `x` on a character of a comment (the cursor forced there)
        let b = Self.run(Self.chars("x"), cursor: (Self.note as NSString).substring(to: inside).count)
        #expect(b.text == Self.note)
        #expect(Self.run(Self.chars("x"), cursor: (Self.note as NSString).substring(to: inside).count, readOnly: nil).text != Self.note)
        // the guard's own rule
        let ro = NSRange(location: 10, length: 5)
        #expect(TextBuffer.guarded(location: 12, length: 1, readOnly: ro) == nil)
        #expect(TextBuffer.guarded(location: 10, length: 2, readOnly: ro) == nil)
        #expect(TextBuffer.guarded(location: 10, length: 0, readOnly: ro) == 0)
        #expect(TextBuffer.guarded(location: 8, length: 4, readOnly: ro) == 2)
        #expect(TextBuffer.guarded(location: 15, length: 3, readOnly: ro) == 3)
        var t = TextBuffer(text: "0123456789abcdefghij")
        t.readOnly = ro
        t.replaceCharacters(from: 0, to: 0, with: "XY")
        #expect(t.readOnly == NSRange(location: 12, length: 5))
        t.replaceCharacters(from: 18, to: 19, with: "")
        #expect(t.readOnly == NSRange(location: 12, length: 5))
    }

    @Test(":%s leaves matches inside the range alone and still changes the ones before it")
    func substitute() {
        let text = "Olá.\nOutra.\n\n## Comentários\n\n> [!comment] @ana · 2026-12-07 21:02 ^c1\n> Oi."
        let ns = text as NSString
        let h = ns.range(of: "## Comentários").location
        let ro = NSRange(location: h - 1, length: ns.length - (h - 1))
        func sub(_ readOnly: NSRange?) -> String {
            var state = VimState.initial
            var b = TextBuffer(text: text, cursor: 0)
            for k in Self.chars(":%s/O/0/g") + [.return] {
                b.readOnly = readOnly
                b.edits = []
                let r = VimEngine.handle(k, state: state, buffer: b)
                state = r.state
                b = r.buffer
            }
            return b.text
        }
        let guarded = sub(ro)
        #expect(guarded.hasPrefix("0lá.\n0utra."))
        #expect(guarded.hasSuffix("> Oi."))
        #expect(sub(nil).hasSuffix("> 0i."))
    }

    /// A note whose last visible line sits right on the folded section.
    static let tight = "Corpo.\nÚltima.\n## Comentários\n\n> Oi."
    static var tightHidden: NSRange {
        let h = (tight as NSString).range(of: "## Comentários").location
        return NSRange(location: h - 1, length: (tight as NSString).length - (h - 1))
    }

    static func runState(_ keys: [VimInput], cursor: Int, text: String, readOnly: NSRange?, marks: [Character: Int] = [:]) -> (VimState, TextBuffer) {
        var state = VimState.initial
        state.marks = marks
        var b = TextBuffer(text: text, cursor: cursor)
        for k in keys {
            b.readOnly = readOnly
            b.edits = []
            let r = VimEngine.handle(k, state: state, buffer: b)
            state = r.state
            b = r.buffer
        }
        return (state, b)
    }

    @Test("yyp on the last visible line puts below it, before the folded section")
    func putBelowLastVisible() {
        let line1 = "Corpo.\n".count
        let (st, b) = Self.runState(Self.chars("yyp"), cursor: line1, text: Self.tight, readOnly: Self.tightHidden)
        #expect(b.text == "Corpo.\nÚltima.\nÚltima.\n## Comentários\n\n> Oi.")
        #expect(b.cursor == "Corpo.\nÚltima.\n".count)
        #expect(st.history.undo.count == 1)
        // P above it is a plain insert
        #expect(Self.runState(Self.chars("yyP"), cursor: line1, text: Self.tight, readOnly: Self.tightHidden).1.text
            == "Corpo.\nÚltima.\nÚltima.\n## Comentários\n\n> Oi.")
    }

    @Test("a put the range refuses changes nothing: no undo step, marks and cursor stay")
    func refusedPut() {
        let inside = Self.tight.count - 2 // on "i" of "Oi."
        var st = VimState.initial
        st.defaultRegister = Register(text: "x\n", kind: .linewise)
        st.marks = ["a": 3, "c": inside]
        var b = TextBuffer(text: Self.tight, cursor: inside)
        b.readOnly = Self.tightHidden
        let r = VimEngine.handle(.character("P"), state: st, buffer: b)
        #expect(r.buffer.text == Self.tight)
        #expect(r.buffer.cursor == inside)
        #expect(r.state.marks["a"] == 3 && r.state.marks["c"] == inside)
        #expect(r.state.marks["["] == nil)
        #expect(r.state.history.undo.isEmpty)
    }

    @Test("dG and visual d across the boundary: the register holds what went, marks move by it")
    func deleteAcross() {
        let oi = (Self.tight as NSString).range(of: "Oi.").location
        let oiChar = (Self.tight as NSString).substring(to: oi).count
        // dG from the last visible line: that line only
        var (st, b) = Self.runState(Self.chars("dG"), cursor: "Corpo.\n".count, text: Self.tight,
                                    readOnly: Self.tightHidden, marks: ["c": oiChar])
        #expect(b.text == "Corpo.\n## Comentários\n\n> Oi.")
        #expect(st.defaultRegister.text.trimmingCharacters(in: .newlines) == "Última.")
        #expect(st.defaultRegister.kind == .linewise)
        #expect(st.marks["c"] == oiChar - "\nÚltima.".count)
        // visual from inside the first line to the end of the note
        (st, b) = Self.runState(Self.chars("llvGd"), cursor: 0, text: Self.tight,
                                readOnly: Self.tightHidden, marks: ["c": oiChar])
        #expect(b.text == "Co\n## Comentários\n\n> Oi.")
        #expect(st.defaultRegister.text == "rpo.\nÚltima.")
        #expect(st.marks["c"] == oiChar - "rpo.\nÚltima.".count)
        // without the range both take everything they cover
        #expect(Self.runState(Self.chars("dG"), cursor: "Corpo.\n".count, text: Self.tight, readOnly: nil).1.text == "Corpo.")
    }
}
