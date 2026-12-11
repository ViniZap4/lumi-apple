import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// Where a link / file node opens (SPEC-PARTE2 §6 `gf` vs `⌃w f`).
public enum StructuredOpenTarget: Sendable, Equatable {
    case current
    case split
    /// An http(s) URL for the browser.
    case external
}

/// Links written inside a board's cards / a canvas's text nodes
/// (batch 2026-12-02 follow-up #1). Their prose reports the link under
/// the pointer (`markdownTrackedLinkHover`); the host's hover card gets
/// it too, and a click on the card / node follows the hovered link with
/// the shared resolver, from the board's own path (the host's `open`).
@MainActor
public final class StructuredLinks {
    /// The link under the pointer, nil when none.
    public private(set) var hovered: URL?
    /// Follow a link (the host resolves it from the note's path; ⌘ /
    /// ⇧⌘ come from the click event).
    public var open: ((URL) -> Void)?
    /// The host's hover card hook.
    public var hover: MarkdownLinkHover?
    /// The host's link drag (SPEC-NAVEGACAO §5.6), resolved from the
    /// board's path like `open`.
    public var drag: MarkdownLinkDrag?

    public init() {}

    /// A press that started on the hovered link and moved: the book path
    /// it drags, nil when the press is not on an internal note link (the
    /// board's own card drag goes on).
    public func dragPath() -> String? {
        guard let url = hovered, let drag else { return nil }
        return drag.path(url)
    }

    #if canImport(AppKit)
    /// Starts the hovered link's drag; true = the press is a link drag.
    @discardableResult
    public func beginDrag(ended: (() -> Void)? = nil) -> Bool {
        guard let path = dragPath(), let drag else { return false }
        return LinkDragSession.begin(path: path, title: NoteTree.stem(path), detached: { drag.detached($0) }, ended: ended)
    }
    #endif

    /// What the prose calls.
    public var tracker: MarkdownLinkHover {
        MarkdownLinkHover { [weak self] url, rect in
            guard let self else { return false }
            self.hovered = url
            _ = self.hover?.handle(url, rect)
            return true
        }
    }

    /// A click landed on the card / node: follow the hovered link. True
    /// = followed (the click does nothing else).
    @discardableResult
    public func click() -> Bool {
        guard let url = hovered, let open else { return false }
        open(url)
        return true
    }
}

public extension EnvironmentValues {
    /// The structured host's link router (nil outside one).
    @Entry var structuredLinks: StructuredLinks? = nil
}

/// The key handler of the structured view on screen, for hosts that
/// route keys themselves (the macOS shell's `NSEvent` monitor sees keys
/// before SwiftUI). Set while a board / canvas is visible.
@MainActor
public enum StructuredKeyRouting {
    public private(set) static var current: ((StructuredKey) -> Bool)?
    private static var owner: ObjectIdentifier?

    public static func install(_ owner: AnyObject, _ handler: @escaping (StructuredKey) -> Bool) {
        self.owner = ObjectIdentifier(owner)
        current = handler
    }

    public static func uninstall(_ owner: AnyObject) {
        guard self.owner == ObjectIdentifier(owner) else { return }
        self.owner = nil
        current = nil
    }
}

extension StructuredKey {
    /// SwiftUI key press → structured key.
    init?(press: KeyPress) {
        let mods = press.modifiers
        let name: String
        switch press.key {
        case .upArrow: name = "ArrowUp"
        case .downArrow: name = "ArrowDown"
        case .leftArrow: name = "ArrowLeft"
        case .rightArrow: name = "ArrowRight"
        case .return: name = "Enter"
        case .escape: name = "Escape"
        case .delete: name = "Backspace"
        case .deleteForward: name = "Delete"
        case .tab: name = "Tab"
        default:
            guard !press.characters.isEmpty else { return nil }
            var c = press.characters
            if mods.contains(.control) {
                // ⌃letter may arrive as a control code.
                if let v = c.unicodeScalars.first?.value, v >= 1, v <= 26, let s = Unicode.Scalar(v + 0x60) { c = String(s) }
                c = c.lowercased()
            }
            if c == "\u{19}" { name = "Tab" } else { name = c }
        }
        self.init(name, shift: mods.contains(.shift), ctrl: mods.contains(.control), meta: mods.contains(.command), alt: mods.contains(.option))
    }
}

/// Shared look for the structured views.
enum StructuredStyle {
    /// JSON Canvas presets 1–6 (Obsidian's palette).
    static func preset(_ n: Int) -> Color {
        switch n {
        case 1: return Color(hex: "#fb464c")
        case 2: return Color(hex: "#e9973f")
        case 3: return Color(hex: "#e0de71")
        case 4: return Color(hex: "#44cf6e")
        case 5: return Color(hex: "#53dfdd")
        default: return Color(hex: "#a882ff")
        }
    }

    static let presetNames = ["red", "orange", "yellow", "green", "cyan", "purple"]
    /// The preset colors' names in the UI language.
    static var presetLabels: [String] { presetNames.map { L("projects.color." + $0) } }

    static func color(_ c: CanvasColor?) -> Color? {
        switch c {
        case let .preset(n)?: return preset(n)
        case let .hex(h)?: return Color(hex: expandHex(h))
        case nil: return nil
        }
    }

    static func expandHex(_ h: String) -> String {
        let s = h.dropFirst()
        guard s.count == 3 else { return h }
        return "#" + s.map { "\($0)\($0)" }.joined()
    }

    /// Motion for card moves / viewport easing (SPEC-PARTE2 §1).
    /// Cards making room, landings and viewport easing travel: glide.
    static func animation(_ enabled: Bool, _ duration: Double = 0.18) -> Animation? {
        enabled ? LumiSpring.glide.animation : nil
    }
}

/// Parsed-markdown cache for card / node bodies (parsing on every render
/// of a large board is wasteful).
@MainActor
final class ProseCache {
    static let shared = ProseCache()
    private var docs: [String: MarkdownDocument] = [:]
    private var order: [String] = []

    func document(_ text: String) -> MarkdownDocument {
        if let d = docs[text] { return d }
        let d = MarkdownParser.parse(text)
        docs[text] = d
        order.append(text)
        if order.count > 400 {
            docs[order.removeFirst()] = nil
        }
        return d
    }
}

/// The shared prose renderer, compact variant (kanban cards, canvas text
/// nodes, file previews): same blocks and theme as the reader, smaller
/// scale, no stagger, heavy embeds collapsed.
struct CompactProse: View {
    let text: String
    var scale: Double = 0.86

    var body: some View {
        MarkdownView(ProseCache.shared.document(text))
            .environment(\.markdownScale, scale)
            .environment(\.markdownStagger, false)
            .environment(\.markdownLite, true)
    }
}
