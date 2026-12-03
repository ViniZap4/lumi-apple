import Foundation
import LumiKit

// MARK: - Converting links (CONTRACT links §3, `links.convert`)

extension AppState {
    /// The hover card's "converter em link markdown" for a wikilink
    /// written in an editable note; nil hides the action.
    func hoverConvertAction(_ source: HoverLinkSource) -> (() -> Void)? {
        nil
    }
}
