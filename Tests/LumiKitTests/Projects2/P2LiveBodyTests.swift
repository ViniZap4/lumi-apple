import Foundation
import Testing
@testable import LumiKit

/// Owner feedback on v0.4.1: the issue panel's lower part IS the note.
/// The panel mounts the note's live editor over the note's own document,
/// showing only its editable window (no frontmatter, no comments); edits
/// stay minimal ranged ops on the note; the rows become properties →
/// "daqui vai para" → the body → comments.
@MainActor
@Suite("Issue panel: the body is the note's live editor")
struct P2LiveBodyTests {
    static let note = """
    ---
    lumi: issue
    title: O painel é a nota
    ---

    # O painel é a nota

    - [ ] uma tarefa

    ## Comentários

    > [!comment] @vinizap · 2026-12-07 21:02 ^c1
    > Primeiro.

    """

    final class Doc: CollaborativeDocument {
        var text: String
        var isEditable = true
        var changeHandler: ((DocumentChange) -> Void)?
        var applied: [[TextEdit]] = []
        var undos = 0
        init(_ text: String) { self.text = text }
        func applyLocal(_ edits: [TextEdit]) { applied.append(edits); text = TextEdit.apply(edits, to: text) }
        func undo() -> Bool { undos += 1; return true }
        func redo() -> Bool { false }
        func breakUndoGroup() {}
        /// A peer's (or a comment op's) edit.
        func remote(_ edits: [TextEdit]) { text = TextEdit.apply(edits, to: text); changeHandler?(.remote(edits)) }
    }

    @Test("the window skips the frontmatter and stops before the comments section")
    func window() {
        let shown = P2BodyEdit.shown(Self.note)
        #expect(shown == "# O painel é a nota\n\n- [ ] uma tarefa")
        // no frontmatter, no comments: the whole text but its trailing newlines
        #expect(P2BodyEdit.shown("Só texto.\n\n") == "Só texto.")
        // an unclosed fence is text
        #expect(P2BodyEdit.shown("---\nnão fecha") == "---\nnão fecha")
        // splice puts the window back between the hidden parts
        let full = P2BodyEdit.splice(Self.note, shown: "# Novo\n\nCorpo")
        #expect(full.hasPrefix("---\nlumi: issue"))
        #expect(full.contains("# Novo\n\nCorpo\n\n## Comentários"))
        #expect(P2BodyEdit.shown(full) == "# Novo\n\nCorpo")
    }

    @Test("local edits reach the note shifted past the frontmatter, as the same ranged ops")
    func localEdits() {
        let base = Doc(Self.note)
        let doc = PanelBodyDocument(base: base)
        #expect(doc.text == "# O painel é a nota\n\n- [ ] uma tarefa")
        var got: [DocumentChange] = []
        doc.changeHandler = { got.append($0) }
        var full: String?
        doc.onFullText = { full = $0 }
        let lo = doc.range.lowerBound
        // type after the heading (offset in the window)
        let e = TextEdit(location: 2, length: 0, replacement: "Novo: ")
        doc.applyLocal([e])
        #expect(base.applied == [[TextEdit(location: lo + 2, length: 0, replacement: "Novo: ")]])
        #expect(doc.text == "# Novo: O painel é a nota\n\n- [ ] uma tarefa")
        #expect(got.isEmpty)   // the editor already shows it
        #expect(full == base.text)
        #expect(base.text.contains("## Comentários"))
    }

    @Test("a peer's edit and a comment appended below reach the editor as the window's minimal edit")
    func remoteEdits() {
        let base = Doc(Self.note)
        let doc = PanelBodyDocument(base: base)
        var got: [DocumentChange] = []
        doc.changeHandler = { got.append($0) }
        // a comment appended at the end: outside the window, nothing to replay
        base.remote([TextEdit(location: (base.text as NSString).length, length: 0, replacement: "\n> [!comment] @ana · 2026-12-08 10:00 ^c2\n> Dois.\n")])
        #expect(got.isEmpty)
        // a peer ticks the task inside the window
        let ns = base.text as NSString
        let at = ns.range(of: "[ ]").location + 1
        base.remote([TextEdit(location: at, length: 1, replacement: "x")])
        #expect(doc.text.hasSuffix("- [x] uma tarefa"))
        #expect(got.count == 1)
        if case let .remote(edits)? = got.first {
            #expect(edits.count == 1 && edits[0].replacement == "x")
            #expect(edits[0].location == (doc.text as NSString).range(of: "[x]").location + 1)
        } else {
            Issue.record("expected a remote edit")
        }
        // undo goes to the note (the CRDT's own-edit undo)
        doc.undo()
        #expect(base.undos == 1)
    }

    @Test("typing a comments heading moves the cut; the editor is told")
    func headingMovesCut() {
        let base = Doc("Corpo\n")
        let doc = PanelBodyDocument(base: base)
        var got: [DocumentChange] = []
        doc.changeHandler = { got.append($0) }
        doc.applyLocal([TextEdit(location: 5, length: 0, replacement: "\n\n## Comments")])
        #expect(doc.text == "Corpo")
        #expect(got.count == 1)
    }

    static func open(live: Bool) async throws -> P2ViewModel {
        let cfg = P2Config.parseYAML(P2PanelKeysTests.yaml)
        let mem = MemoryProjectBackend(texts: [
            "Projetos/mac.md": "---\nlumi: project\ntitle: mac\nstatus: active\n---\n",
            "Issues/LUMI-271.md": P2PanelKeysTests.issue,
        ], today: "2026-12-08")
        mem.p2 = cfg
        let vm = P2ViewModel(memory: mem, scope: "Projetos/mac.md", config: cfg)
        vm.panelLiveBody = live
        await vm.reload()
        vm.setView(.board)
        vm.click("Issues/LUMI-271.md")
        vm.openPanel()
        for _ in 0..<100 where vm.panelInfo.tasks.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        return vm
    }

    @Test("rows: properties → daqui vai para → the body → comments; J lands on the body; Enter goes in, Esc comes back")
    func rows() async throws {
        let vm = try await Self.open(live: true)
        let kinds = vm.panelRows.map(\.kind)
        let fields = vm.panelFields.count
        #expect(Array(kinds.prefix(fields)) == Array(repeating: "field", count: fields))
        #expect(kinds.dropFirst(fields).first == "flow")
        #expect(!kinds.contains("task"))
        #expect(kinds.firstIndex(of: "flow")! < kinds.firstIndex(of: "body")!)
        #expect(kinds.firstIndex(of: "body")! < kinds.firstIndex(of: "comment")!)
        vm.handleKey("J")
        #expect(vm.panelCurrentRow == .body)
        let token = vm.panelEditorFocus
        #expect(vm.handleKey("<CR>"))
        #expect(vm.panelEditing && vm.panelEditorFocus == token + 1)
        vm.leaveBodyEditor()
        #expect(!vm.panelEditing && vm.panelFocused && vm.panelCurrentRow == .body)
        // on a property row `e` edits the property (SPEC-PROPRIEDADES §9);
        // `i` from any row goes into the body
        vm.handleKey("K")
        #expect(vm.panelCurrentRow == .field(0))
        vm.handleKey("e")
        #expect(vm.propEdit == .edit("status") && !vm.panelEditing)
        vm.endPropEdit()
        vm.handleKey("i")
        #expect(vm.panelEditing && vm.panelCurrentRow == .body && vm.bodyDraft == nil)
        // a click elsewhere: the editor lets go, the panel keeps its row
        vm.bodyEditorBlurred()
        #expect(!vm.panelEditing)
    }

    @Test("the note edited in the panel: progress and comments follow the new text")
    func followsText() async throws {
        let vm = try await Self.open(live: true)
        let before = vm.panelInfo.progress?.counts.done ?? 0
        let text = vm.panelText.replacingOccurrences(of: "- [/] corpo interativo", with: "- [x] corpo interativo")
        vm.panelNoteChanged(text, path: "Issues/LUMI-271.md")
        #expect((vm.panelInfo.progress?.counts.done ?? 0) == before + 1)
        #expect(vm.panelInfo.comments.count == 2)
        // another note's text is ignored
        vm.panelNoteChanged("x", path: "Issues/outra.md")
        #expect(vm.panelInfo.comments.count == 2)
    }

    @Test("without a live editor the rendered body keeps its task rows")
    func fallback() async throws {
        let vm = try await Self.open(live: false)
        #expect(vm.panelRows.contains(.task(0)) && !vm.panelRows.contains(.body))
    }
}
