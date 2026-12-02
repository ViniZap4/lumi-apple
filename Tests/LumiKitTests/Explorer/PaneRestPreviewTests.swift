import Testing
@testable import LumiKit

/// A split pane reused for another note (SPEC-PARTE2 §3): the REST preview
/// never shows the previous note, and late fetches never land.
@Suite("PaneRestPreview")
struct PaneRestPreviewTests {
    @Test("a new note clears the old body at once")
    func switchClears() {
        var p = PaneRestPreview()
        let a = p.begin("a.md")
        p.deliver(a, text: "body of a")
        #expect(p.text(for: "a.md") == "body of a")
        _ = p.begin("b.md")
        #expect(p.text(for: "b.md") == nil)
        #expect(p.text(for: "a.md") == nil)
    }

    @Test("the previous note's slower fetch is dropped")
    func lateFetchDropped() {
        var p = PaneRestPreview()
        let a = p.begin("a.md")
        let b = p.begin("b.md")
        let landedB = p.deliver(b, text: "body of b")
        let landedA = p.deliver(a, text: "body of a")
        #expect(landedB)
        #expect(!landedA)
        #expect(p.text(for: "b.md") == "body of b")
        let failedA = p.fail(a, error: "boom")
        #expect(!failedA)
        #expect(p.error(for: "b.md") == nil)
    }

    @Test("an error belongs to its note; unbind makes pending fetches stale")
    func errorsAndReset() {
        var p = PaneRestPreview()
        let a = p.begin("a.md")
        let failed = p.fail(a, error: "offline")
        #expect(failed)
        #expect(p.error(for: "a.md") == "offline")
        #expect(p.error(for: "b.md") == nil)
        let again = p.begin("a.md")
        #expect(p.error(for: "a.md") == nil)
        p.reset()
        let late = p.deliver(again, text: "late")
        #expect(!late)
        #expect(p.text(for: "a.md") == nil)
    }
}
