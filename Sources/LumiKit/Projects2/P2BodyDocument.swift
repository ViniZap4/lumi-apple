import Foundation

// The issue panel's body IS the note (SPEC-QUADRO-VIVO §11, LUMI-291
// feedback): the panel mounts the same live editor the app uses for a
// note, over the note's own document (the CRDT session, or the local
// buffer), but shows only the editable window of it: the frontmatter
// (the properties are the panel's header) and the comments section
// (the timeline below) stay out. Edits stay minimal ranged ops on the
// note's document; undo stays the user's own.

extension P2BodyEdit {
    /// The editable window of a note's text, in UTF-16 offsets: after the
    /// frontmatter block (and the blank lines under it), up to the
    /// comments section (its heading, the callouts) and the trailing
    /// newlines.
    public static func window(_ text: String) -> Range<Int> {
        let lo = frontmatterEnd(text)
        let comments = QVComments.parse(text).comments.filter { !$0.malformed }
        let hi = editable(text, comments: comments).utf16.count
        return lo..<max(lo, hi)
    }

    /// UTF-16 offset just past the frontmatter block and the blank lines
    /// that follow it; 0 without frontmatter.
    static func frontmatterEnd(_ text: String) -> Int {
        let u = Array(text.utf16)
        func lineEnd(_ from: Int) -> Int { var i = from; while i < u.count, u[i] != 10 { i += 1 }; return i }
        func line(_ from: Int) -> String { String(decoding: u[from..<lineEnd(from)], as: UTF16.self).trimmingCharacters(in: .whitespaces) }
        guard u.count >= 3, line(0) == "---" else { return 0 }
        var i = lineEnd(0) + 1
        while i <= u.count {
            let e = lineEnd(i)
            if i < u.count, line(i) == "---" || line(i) == "..." {
                var after = min(u.count, e + 1)
                // the blank lines under the block belong to it
                while after < u.count {
                    let le = lineEnd(after)
                    guard line(after).isEmpty, le < u.count else { break }
                    after = le + 1
                }
                return after
            }
            if e >= u.count { break }
            i = e + 1
        }
        return 0   // an unclosed fence is text
    }

    /// The window's text of `full`.
    public static func shown(_ full: String) -> String { slice(full, window(full)) }

    /// `full` with its window replaced by `shown` (the local buffer's sink).
    public static func splice(_ full: String, shown: String) -> String {
        let r = window(full)
        let u = Array(full.utf16)
        return String(decoding: u[0..<r.lowerBound], as: UTF16.self) + shown + String(decoding: u[r.upperBound...], as: UTF16.self)
    }

    static func slice(_ full: String, _ r: Range<Int>) -> String {
        let u = Array(full.utf16)
        let lo = min(r.lowerBound, u.count), hi = min(max(lo, r.upperBound), u.count)
        return String(decoding: u[lo..<hi], as: UTF16.self)
    }
}

/// A collaborative document that shows the editor one window of another
/// (`P2BodyEdit.window`): local edits shift into the note's coordinates
/// and go to it as the same ranged ops; the note's changes (a peer, an
/// undo, a comment appended below) reach the editor as the minimal edit of
/// the window. The window is recomputed after every change, so a heading
/// typed as `## Comentários` simply moves the cut.
@MainActor
public final class PanelBodyDocument: CollaborativeDocument {
    public let base: CollaborativeDocument
    public private(set) var range: Range<Int>
    private var shown: String
    public var changeHandler: ((DocumentChange) -> Void)?
    /// The note's whole text after any change (the panel's progress line,
    /// comments and timeline follow it).
    public var onFullText: ((String) -> Void)?

    public init(base: CollaborativeDocument) {
        self.base = base
        let full = base.text
        range = P2BodyEdit.window(full)
        shown = P2BodyEdit.slice(full, range)
        base.changeHandler = { [weak self] change in self?.baseChanged(change) }
    }

    public var text: String { shown }
    public var isEditable: Bool { base.isEditable }

    public func applyLocal(_ edits: [TextEdit]) { forward(edits) { self.base.applyLocal($0) } }
    public func applyOp(_ edits: [TextEdit]) { forward(edits) { self.base.applyOp($0) } }
    public func applyAI(_ edits: [TextEdit]) { forward(edits) { self.base.applyAI($0) } }

    @discardableResult public func undo() -> Bool { base.undo() }
    @discardableResult public func redo() -> Bool { base.redo() }
    public func breakUndoGroup() { base.breakUndoGroup() }

    /// The window's edits in the note's coordinates (sequential edits stay
    /// sequential: every one is inside the window, which starts at `lo`).
    public static func shift(_ edits: [TextEdit], by lo: Int) -> [TextEdit] {
        edits.map { TextEdit(location: $0.location + lo, length: $0.length, replacement: $0.replacement) }
    }

    private func forward(_ edits: [TextEdit], _ apply: ([TextEdit]) -> Void) {
        guard !edits.isEmpty else { return }
        let expected = TextEdit.apply(edits, to: shown)
        apply(Self.shift(edits, by: range.lowerBound))
        refresh(from: expected, undo: false)
    }

    private func baseChanged(_ change: DocumentChange) {
        if case .undo = change { refresh(from: shown, undo: true) } else { refresh(from: shown, undo: false) }
    }

    /// Re-cut the window from the note's text; the editor gets the minimal
    /// edit from what it shows (`old`) to the new window.
    private func refresh(from old: String, undo: Bool) {
        let full = base.text
        range = P2BodyEdit.window(full)
        let now = P2BodyEdit.slice(full, range)
        shown = now
        if now != old, let e = TextDiff.edit(from: old, to: now) {
            changeHandler?(undo ? .undo([e]) : .remote([e]))
        }
        onFullText?(full)
    }
}
