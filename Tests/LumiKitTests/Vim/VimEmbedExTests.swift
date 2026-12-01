import Testing
import Foundation
@testable import LumiKit

private func ex(_ command: String, on text: String, cursor: Int = 0) -> (VimState, TextBuffer) {
    var state = VimState.initial
    var buffer = TextBuffer(text: text, cursor: cursor)
    for ch in ":" + command {
        let r = VimEngine.handle(.character(ch), state: state, buffer: buffer)
        state = r.state
        buffer = r.buffer
    }
    let r = VimEngine.handle(.return, state: state, buffer: buffer)
    return (r.state, r.buffer)
}

@Suite("Vim — :imgsize / :imgalign on the cursor's embed line")
struct VimEmbedExTests {
    let note = "# Fotos\n![[foto.png|400|center]]\nfim"

    @Test(":imgsize replaces only the size field")
    func size() {
        let (_, b) = ex("imgsize 640", on: note, cursor: 10)
        #expect(b.text == "# Fotos\n![[foto.png|640|center]]\nfim")
        let (_, b2) = ex("imgsize 100%x800", on: note, cursor: 10)
        #expect(b2.text == "# Fotos\n![[foto.png|100%x800|center]]\nfim")
    }

    @Test(":imgalign inserts / replaces / removes the alignment")
    func align() {
        #expect(ex("imgalign right", on: note, cursor: 10).1.text == "# Fotos\n![[foto.png|400|right]]\nfim")
        #expect(ex("imgalign none", on: note, cursor: 10).1.text == "# Fotos\n![[foto.png|400]]\nfim")
        #expect(ex("imgalign left", on: "![Gato](cat.png)").1.text == "![Gato|left](cat.png)")
    }

    @Test(":imgsize original removes the field; u undoes")
    func originalAndUndo() {
        let (st, b) = ex("imgsize original", on: note, cursor: 10)
        #expect(b.text == "# Fotos\n![[foto.png|center]]\nfim")
        let u = VimEngine.handle(.character("u"), state: st, buffer: b)
        #expect(u.buffer.text == note)
    }

    @Test("errors: no embed on the line, bad argument, missing argument")
    func errors() {
        let (s1, b1) = ex("imgsize 400", on: note, cursor: 0)
        #expect(b1.text == note && s1.message?.isError == true)
        let (s2, b2) = ex("imgsize huge", on: note, cursor: 10)
        #expect(b2.text == note && s2.message?.isError == true)
        let (s3, _) = ex("imgalign", on: note, cursor: 10)
        #expect(s3.message?.isError == true)
    }
}
