import Foundation
import LumiKit

// Date tokens as chips (SPEC-DATES §1 reader, DESIGN-LANGUAGE §5): every
// surface that renders note text — Reading, Live Preview (off the cursor
// line), canvas text nodes, the issue header — turns `📅 2026-12-15`,
// `✅ …`, `⏳ …`, `🛫 …`, `(@2026-12-03 18:00)`, `@{…}`, `[due:: …]` into
// a small chip: a line glyph and a localised short label ("hoje", "15
// dez"), toned by state. Presentation only: the text keeps its tokens
// and copy returns them.

/// One date token of a run of text, ready to draw.
public struct DateChipSpec: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case normal, today, overdue, muted }
    /// UTF-16 range of the token in the scanned string.
    public var range: NSRange
    public var icon: DateIcon
    public var label: String
    public var tone: Tone
    /// The token as written (tooltip, copy).
    public var raw: String
}

public enum DateChips {
    /// The device's local date, `YYYY-MM-DD`.
    public static func today(_ now: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1)
    }

    /// Whether `s` might hold a token (cheap pre-check before the reader).
    public static func mayContain(_ s: String) -> Bool {
        guard s.count >= 10 else { return false }
        for u in s.unicodeScalars {
            switch u.value {
            case 0x1F4C5, 0x1F4C6, 0x1F5D3, 0x23F3, 0x231B, 0x1F6EB, 0x2795, 0x2705, 0x274C, 0x1F501, 0x40, 0x5B: return true
            default: continue
            }
        }
        return false
    }

    /// The chips of one line (or inline text run). `done` = the text
    /// belongs to a done / cancelled task (every chip reads muted).
    public static func scan(_ s: String, today: String, done: Bool = false) -> [DateChipSpec] {
        guard mayContain(s) else { return [] }
        let g = GS(s)
        let toks = Ops.parseDateTokens(g)
        guard !toks.isEmpty else { return [] }
        let utf8 = s.utf8
        func u16(_ o: Int) -> Int {
            let i = utf8.index(utf8.startIndex, offsetBy: min(o, utf8.count))
            return i.utf16Offset(in: s)
        }
        // A line with a done / cancelled date is done (✅ / ❌).
        let done = done || toks.contains { $0.field.str == "done" || $0.field.str == "cancelled" }
        var out: [DateChipSpec] = []
        for t in toks {
            let field = t.field.str
            guard field != "priority" else { continue }
            let a = u16(t.start), b = u16(t.end)
            guard b > a else { continue }
            let raw = (s as NSString).substring(with: NSRange(location: a, length: b - a))
            var time = ""
            if t.tStart >= 0, t.tEnd > t.tStart, let hm = Ops.normTime(GS(bytes: Array(g.b[t.tStart..<t.tEnd]))) { time = hm.str }
            let value = t.value.str
            out.append(spec(field: field, value: value, time: time, raw: raw, range: NSRange(location: a, length: b - a), today: today, done: done))
        }
        return out
    }

    static func spec(field: String, value: String, time: String, raw: String, range: NSRange, today: String, done: Bool) -> DateChipSpec {
        var icon: DateIcon
        var tone: DateChipSpec.Tone = .normal
        var label: String
        switch field {
        case "time":
            return DateChipSpec(range: range, icon: .time, label: value, tone: done ? .muted : .normal, raw: raw)
        case "recurrence":
            return DateChipSpec(range: range, icon: .recurrence, label: CardFieldInput.ruleLabel(value), tone: done ? .muted : .normal, raw: raw)
        case "remind": icon = .remind
        case "scheduled": icon = .scheduled
        case "start": icon = .start
        case "done": icon = .done
        case "created": icon = .created
        case "cancelled": icon = .cancelled
        default: icon = .due
        }
        let day = String(value.prefix(10))
        label = KanbanCardMeta.dueLabel(day, today: today)
        var hm = time
        if hm.isEmpty, value.count > 11 { hm = String(value.dropFirst(11)) }
        if !hm.isEmpty { label += " " + hm }
        if done || ["done", "created", "cancelled"].contains(field) {
            tone = .muted
        } else if field == "due" || field == "date", day < today {
            tone = .overdue
            icon = .overdue
        } else if day == today {
            tone = .today
        }
        return DateChipSpec(range: range, icon: icon, label: label, tone: tone, raw: raw)
    }
}
