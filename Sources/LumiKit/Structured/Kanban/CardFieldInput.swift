import Foundation

/// What the card panel's in-place property editors read (SPEC-QUADRO-VIVO
/// §11): a day typed the way people say it, recurrence rules and their
/// localized labels. Pure; the panel commits one card op per field.
public enum CardFieldInput {
    /// A due / reminder day from what was typed: `hoje` / `today`,
    /// `amanhã` / `tomorrow`, `+3` / `3d` (days), `+2w` / `2s` (weeks),
    /// `2026-12-24`, `24/12`, `24/12/2026`. `.some(nil)` clears ("", `-`);
    /// nil = not a day.
    public static func day(_ raw: String, today: String) -> String?? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty || s == "-" { return .some(nil) }
        guard let base = KanbanCardMeta.day(today) else { return nil }
        let utc = TimeZone(identifier: "UTC")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        func plus(_ days: Int) -> String {
            KanbanCardMeta.today(cal.date(byAdding: .day, value: days, to: base) ?? base, timeZone: utc)
        }
        switch s {
        case "hoje", "hj", "today", "tod": return .some(plus(0))
        case "amanhã", "amanha", "tomorrow", "tom": return .some(plus(1))
        case "ontem", "yesterday": return .some(plus(-1))
        default: break
        }
        if let m = s.wholeMatch(of: /\+?(\d{1,3})\s*([dsw]?)/) {
            let n = Int(m.1) ?? 0
            let unit = String(m.2)
            // a bare number needs its "+" (else it reads as a day of the month)
            if unit.isEmpty, !s.hasPrefix("+") { return nil }
            return .some(plus(unit == "w" || unit == "s" ? n * 7 : n))
        }
        if s.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil, KanbanCardMeta.day(s) != nil { return .some(s) }
        if let m = s.wholeMatch(of: /(\d{1,2})\/(\d{1,2})(?:\/(\d{4}))?/) {
            let d = Int(m.1) ?? 0, mo = Int(m.2) ?? 0
            let y = m.3.flatMap { Int($0) } ?? cal.component(.year, from: base)
            guard (1...12).contains(mo), (1...31).contains(d),
                  let date = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: 12)),
                  cal.component(.day, from: date) == d else { return nil }
            return .some(KanbanCardMeta.today(date, timeZone: utc))
        }
        return nil
    }

    /// The common recurrence rules (Tasks syntax) and their labels.
    public static var rules: [(String, String)] { [
        ("every day", L("board.rule.every_day")), ("every weekday", L("board.rule.every_weekday")), ("every week", L("board.rule.every_week")),
        ("every 2 weeks", L("board.rule.every_2_weeks")), ("every month", L("board.rule.every_month")), ("every year", L("board.rule.every_year")),
    ] }

    /// Localized label of a rule ("every 2 weeks when done" → "A cada 2
    /// semanas, após concluir"); an unknown rule reads as written.
    public static func ruleLabel(_ rule: String) -> String {
        let lower = rule.lowercased()
        let whenDone = lower.hasSuffix("when done")
        let base = whenDone ? String(lower.dropLast("when done".count)).trimmingCharacters(in: .whitespaces) : lower
        let label = rules.first { $0.0 == base }?.1 ?? rule
        return whenDone && label != rule ? label + L("board.rule.when_done") : label
    }
}
