import SwiftUI
import LumiKit
import LumiUI

/// `LinksPrompt` as a sheet (the converter preview, the move preview).
struct LinksPromptSheet: View {
    let prompt: LinksPrompt
    let onConfirm: (Bool) -> Void
    let onCancel: () -> Void

    var body: some View {
        LinksPreviewView(title: prompt.title, summary: prompt.summary, skipped: prompt.skipped, toggle: prompt.toggle,
                         toggleOn: prompt.toggleOn, confirm: prompt.confirm, onConfirm: onConfirm, onCancel: onCancel)
    }
}
