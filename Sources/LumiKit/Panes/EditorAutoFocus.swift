import Foundation

/// May an editor that just mounted take the keyboard by itself?
///
/// Editors mount late: a server note's editor only after its first
/// SyncStep2, a split pane's after its `.task` bound the document, any
/// editor again after a note switch or a lineage rebuild. Grabbing the
/// first responder unconditionally then stole the keyboard from the pane
/// the user had moved to — and the focus callback made that pane the
/// focused one, so the next explorer `Enter` / link / palette pick
/// changed the wrong pane — or from the floating explorer / palette,
/// whose keys then went into the editor (owner report 2026-12-01: "o
/// split é meio bugado, principalmente quando entra no modo de edição").
/// Only the focused pane's editor, with no overlay up, may; everything
/// else is focused explicitly by the shell (pane moves, overlay close).
public enum EditorAutoFocus {
    public static func allows(owner: PaneLeafID, focused: PaneLeafID, overlayOpen: Bool) -> Bool {
        !overlayOpen && owner == focused
    }
}
