import SwiftUI

/// The one line-icon set for dates (DESIGN-LANGUAGE §5, web
/// `lib/date-icons.ts`): every date / recurrence / reminder chip on the
/// Mac (board cards, agenda, calendar, canvas, card detail, Início Hoje)
/// draws its glyph from here, never an emoji. The note text keeps its
/// tokens (`📅`, `🔁`, `(@…)`); this is presentation only. Same names as
/// the web sprite, mapped 1:1 to SF Symbols.
public enum DateIcon: String, CaseIterable, Sendable {
    case due, time, recurrence, remind, scheduled, start, done, created, cancelled, overdue, globe

    /// The SF Symbol for the glyph.
    public var symbol: String {
        switch self {
        case .due: return "calendar"
        case .time: return "clock"
        case .recurrence: return "arrow.triangle.2.circlepath"
        case .remind: return "bell"
        case .scheduled: return "hourglass"
        case .start: return "flag"
        case .done: return "checkmark.circle"
        case .created: return "plus.circle"
        case .cancelled: return "xmark.circle"
        case .overdue: return "calendar.badge.exclamationmark"
        case .globe: return "globe"
        }
    }

    /// pt-BR name for VoiceOver / tooltips.
    public var label: String {
        switch self {
        case .due: return "prazo"
        case .time: return "hora"
        case .recurrence: return "repete"
        case .remind: return "lembrete"
        case .scheduled: return "agendado"
        case .start: return "início"
        case .done: return "concluído"
        case .created: return "criado"
        case .cancelled: return "cancelado"
        case .overdue: return "atrasado"
        case .globe: return "link"
        }
    }

    /// The glyph at chip size: a template line icon in the surrounding
    /// foreground colour, regular weight (the line weight of the web's
    /// 1.25 px stroke at 12 px), small scale so it never lifts the line.
    public func image(size: CGFloat = 12, weight: Font.Weight = .regular) -> some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size, weight: weight))
            .imageScale(.small)
            .accessibilityLabel(label)
    }
}
