#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Copies what gives access to whoever has it (a token, a link that needs no
/// sign-in): it stays on this device, so no other one gets it through the
/// shared clipboard.
@MainActor
enum DeviceClipboard {
    static func copy(_ s: String) {
        #if canImport(AppKit)
        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.setItems([["public.utf8-plain-text": s]], options: [.localOnly: true])
        #endif
    }
}
