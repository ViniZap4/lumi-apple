import SwiftUI
import LumiKit

/// How a task status looks on the Mac (SPEC-PROJECTS §2.1, LFM 1.3
/// §3.4): the registry's icon token → an SF Symbol, its tone token → a
/// theme colour. Every surface (reader, Live Preview, boards, canvas,
/// agenda, Início) draws statuses through this table.
public enum TaskStatusLook {
    /// SF Symbol for an icon token (unknown or empty → a dashed circle).
    public static func symbol(_ icon: String) -> String {
        switch icon {
        case "circle": return "circle"
        case "check": return "checkmark.circle"
        case "half": return "circle.lefthalf.filled"
        case "cancel": return "xmark.circle"
        case "forward": return "arrow.forward.circle"
        case "calendar": return "calendar.circle"
        case "alert": return "exclamationmark.circle"
        case "question": return "questionmark.circle"
        case "star": return "star.fill"
        case "quote": return "quote.bubble"
        case "info": return "info.circle"
        case "bookmark": return "bookmark.fill"
        case "idea": return "lightbulb"
        case "thumbs-up": return "hand.thumbsup"
        case "thumbs-down": return "hand.thumbsdown"
        case "pin": return "mappin.circle"
        default: return "circle.dashed"
        }
    }

    /// The small badge of a compound marker's modifier.
    public static func modifierSymbol(_ modifier: String) -> String? {
        switch modifier {
        case "!": return "exclamationmark"
        case "?": return "questionmark"
        case "*": return "star.fill"
        default: return nil
        }
    }

    /// The modifier's tone.
    public static func modifierTone(_ modifier: String) -> String {
        TaskModifier.of(GS(modifier))?.tone.str ?? "muted"
    }

    /// SwiftUI colour of a tone token.
    public static func color(_ tone: String, theme: ThemeTokens) -> Color {
        switch tone {
        case "primary", "success": return theme.primary
        case "accent": return theme.accent
        case "secondary": return theme.secondary
        case "warning": return theme.warning
        case "danger": return theme.error
        case "info": return theme.info
        default: return theme.textDim
        }
    }

    /// Platform colour of a tone token in a markdown palette.
    static func platformColor(_ tone: String, palette p: MarkdownPalette) -> MarkdownPlatformColor {
        switch tone {
        case "primary", "success": return p.primary
        case "accent": return p.accent
        case "secondary": return p.secondary
        case "warning": return p.warning
        case "danger": return p.error
        case "info": return p.info
        default: return p.textDim
        }
    }

    /// One status as drawn: icon, tone and type for `symbol` in `set`.
    public struct Resolved: Equatable, Sendable {
        public var status: TaskStatus
        public var modifier: String
        public var symbolName: String { TaskStatusLook.symbol(status.icon.str) }
        public var tone: String { status.tone.str }
        public var isCancelled: Bool { status.type == TaskStatus.cancelled }
        public var isDone: Bool { status.isDone }
        public var isTask: Bool { status.isTask }
        public var inProgress: Bool { status.type == TaskStatus.inProgress }
        /// pt-BR label (`Em andamento · Importante`).
        public var label: String {
            var s = status.name.str
            if let m = TaskModifier.of(GS(modifier)) { s += " · " + m.name.str }
            return s
        }
    }

    public static func resolve(_ symbol: String, modifier: String = "", set: StatusSet = OpsLive.activeStatuses) -> Resolved {
        Resolved(status: set.of(GS(symbol)), modifier: modifier)
    }
}

/// The SwiftUI glyph of a status (boards, agenda, Início, pickers).
public struct TaskStatusGlyph: View {
    let resolved: TaskStatusLook.Resolved
    let size: CGFloat
    @Environment(\.theme) private var theme

    public init(symbol: String, modifier: String = "", size: CGFloat = 13, set: StatusSet = OpsLive.activeStatuses) {
        resolved = TaskStatusLook.resolve(symbol, modifier: modifier, set: set)
        self.size = size
    }

    public var body: some View {
        Image(systemName: resolved.symbolName)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(TaskStatusLook.color(resolved.tone, theme: theme))
            .overlay(alignment: .topTrailing) {
                if let badge = TaskStatusLook.modifierSymbol(resolved.modifier) {
                    Image(systemName: badge)
                        .font(.system(size: size * 0.5, weight: .heavy))
                        .foregroundStyle(TaskStatusLook.color(TaskStatusLook.modifierTone(resolved.modifier), theme: theme))
                        .offset(x: size * 0.35, y: -size * 0.3)
                }
            }
            .accessibilityLabel(resolved.label)
    }
}

/// The status picker as SwiftUI menu items (context menus on cards,
/// agenda rows, Início): the book's statuses and the modifiers.
public struct TaskStatusPickerItems: View {
    let symbol: String
    let modifier: String
    let pick: (TaskStatusChange) -> Void
    let set: StatusSet

    public init(symbol: String, modifier: String, set: StatusSet = OpsLive.activeStatuses, pick: @escaping (TaskStatusChange) -> Void) {
        self.symbol = symbol
        self.modifier = modifier
        self.set = set
        self.pick = pick
    }

    public var body: some View {
        Menu(L("tasks.menu.status")) {
            ForEach(set.list, id: \.symbol) { st in
                Button {
                    pick(.set(symbol: st.symbol.str, modifier: nil))
                } label: {
                    Label("\(st.name.str)  [\(st.symbol.str)]\(st.symbol.str == symbol ? "  ✓" : "")",
                          systemImage: TaskStatusLook.symbol(st.icon.str))
                }
            }
            Divider()
            ForEach(TaskModifier.all, id: \.symbol) { m in
                Button {
                    pick(.set(symbol: nil, modifier: m.symbol.str))
                } label: {
                    Label("\(m.name.str)\(m.symbol.str == modifier ? "  ✓" : "")",
                          systemImage: TaskStatusLook.modifierSymbol(m.symbol.str) ?? "circle")
                }
            }
            if !modifier.isEmpty {
                Button(L("tasks.menu.no_modifier")) { pick(.set(symbol: nil, modifier: "")) }
            }
        }
    }
}
