import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Draws the ambiguous-link notice (CONTRACT links §1) on rendered
/// links: a dashed underline in the warning tone plus the notice text
/// (`lumiLinkNotice`) the tooltip / hover card reads. Quiet: the link
/// keeps its colour and still opens.
enum LinkNoticeDecor {
    static let underline = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDash.rawValue

    /// Decorate every `.link` run of `storage` in `range` the notice
    /// hook flags.
    @MainActor
    static func decorate(_ storage: NSTextStorage, in range: NSRange, palette: MarkdownPalette,
                         notice: MarkdownLinkNotice?) {
        guard let notice, range.length > 0, NSMaxRange(range) <= storage.length else { return }
        var hits: [(NSRange, String)] = []
        storage.enumerateAttribute(.link, in: range) { value, r, _ in
            guard let value else { return }
            let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
            guard let url, url.scheme?.hasPrefix("lumi-") != true, let text = notice.url(url) else { return }
            hits.append((r, text))
        }
        guard !hits.isEmpty else { return }
        storage.beginEditing()
        for (r, text) in hits {
            storage.addAttributes([
                .underlineStyle: underline,
                .underlineColor: palette.warning.withAlphaComponent(0.85),
                .lumiLinkNotice: text,
            ], range: r)
        }
        storage.endEditing()
    }
}
