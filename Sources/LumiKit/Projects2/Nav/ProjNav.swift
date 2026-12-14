import Foundation

// Moving around a v2 project (SPEC-NAVEGACAO-PROJETOS): the pure parts of
// wave N1, a port of lumi-spec `go/projnav` held to `vectors/projnav` by
// ProjNavVectorTests. The six views and their digits (§2), the cursor a
// view shows (§2.1, used by `P2ViewModel.settleCursor`) and the `g`-digits
// machine (§6.3, D4, run by `P2Keymap`). The pane history is `NavHistory`
// with `ProjectNavState` (§5).

/// A project view (§2). The case order is the bar order; `1`–`6` pick them.
public enum P2ViewID: String, Sendable, CaseIterable, Codable {
    case board, list, tree, cycle, roadmap, reports

    /// The view for a digit key 1–6.
    public static func byDigit(_ d: Int) -> P2ViewID? { allCases.indices.contains(d - 1) ? allCases[d - 1] : nil }

    /// The view's digit key.
    public var digit: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    /// `]v` / `[v`: the six with wrap; an unknown view steps from the default.
    public static func step(_ raw: String, by: Int) -> P2ViewID {
        let i = P2ViewID(rawValue: raw).map { $0.digit - 1 } ?? 0
        let n = allCases.count
        return allCases[((i + by) % n + n) % n]
    }

    public func step(by: Int) -> P2ViewID { Self.step(rawValue, by: by) }

    /// What a project opens in with nothing remembered: Quadro, and Lista
    /// for the overview.
    public static func defaultView(overview: Bool) -> P2ViewID { overview ? .list : .board }

    /// A stored preference or a web hash: one of the six ids, or the legacy
    /// `issues` whose `display` (list | board | tree) names the view (Lista
    /// when absent or unknown). nil = not a view.
    public static func parse(_ view: String, display: String = "") -> P2ViewID? {
        if let v = P2ViewID(rawValue: view) { return v }
        guard view == "issues" else { return nil }
        switch display {
        case "list", "board", "tree": return P2ViewID(rawValue: display)
        default: return .list
        }
    }

    /// The view shows issues the cursor can sit on (Relatórios has none).
    public var hasIssueCursor: Bool { self != .reports }

    /// The item this view shows the cursor on (§2.1): the shared cursor
    /// issue when shown; Roadmap the nearest shown ancestor; else the first
    /// item; "" when empty, and always "" in Relatórios.
    public func cursor(shared: String, visible: [String], ancestors: [String] = []) -> String {
        if self == .reports { return "" }
        let shown = Set(visible)
        if !shared.isEmpty, shown.contains(shared) { return shared }
        if self == .roadmap, let a = ancestors.first(where: shown.contains) { return a }
        return visible.first ?? ""
    }
}

/// The `g`-digits machine (§6.3, `GotoKeys`): after `g` the first digit
/// is `1`–`9`, later digits extend the number (capped), `Enter` jumps,
/// `Esc` cancels, any other key drops the sequence and is handled alone.
public enum ProjNavGoto: Equatable, Sendable {
    /// Not a `g`-digits sequence.
    case other
    /// Waiting; the legend shows the text ("g42").
    case pending(String)
    case goto(Int, rest: [String])
    case cancel(rest: [String])
    case drop(rest: [String])

    public static let maxCount = 9999

    public static func keys(_ keys: [String]) -> ProjNavGoto {
        guard keys.first == "g" else { return .other }
        guard keys.count > 1 else { return .pending("g") }
        guard let d = keys[1].first, keys[1].count == 1, ("1"..."9").contains(d) else { return .other }
        var n = 0
        for (i, k) in keys.dropFirst().enumerated() {
            if k.count == 1, let v = k.first?.wholeNumberValue, k.first!.isASCII {
                n = min(maxCount, n * 10 + v)
            } else if k == "<CR>" {
                return .goto(n, rest: Array(keys.dropFirst(i + 2)))
            } else if k == "<Esc>" {
                return .cancel(rest: Array(keys.dropFirst(i + 2)))
            } else {
                return .drop(rest: Array(keys.dropFirst(i + 1)))
            }
        }
        return .pending("g\(n)")
    }
}

/// The keys of the `picker` context (§6.4, SPEC-KEYMAP §4.11), shared by
/// the view, cycle and grouping pickers. `query`: the query has text (or
/// `/` started one); `group`: the cursor is on a group header. nil = the
/// key is text (or, for `<BS>`, edits the query).
public enum ProjNavPickerKeys {
    public static func command(_ tok: String, query: Bool, group: Bool = false) -> String? {
        switch tok {
        case "<C-n>", "<C-j>", "<Down>": return "palette.next"
        case "<C-p>", "<C-k>", "<Up>": return "palette.prev"
        case "<CR>": return group ? "project.fold" : "palette.run"
        case "<Esc>": return query ? "picker.clear" : "palette.close"
        default: break
        }
        guard !query else { return nil }
        switch tok {
        case "j": return "palette.next"
        case "k": return "palette.prev"
        case "G": return "cursor.bottom"
        case "h", "l": return "project.fold"
        case "q": return "palette.close"
        default: return nil
        }
    }

    /// `project.fold`'s `op` for a key (`h` close, `l` open, `Enter` toggle).
    public static func foldOp(_ tok: String) -> String { tok == "h" ? "close" : tok == "l" ? "open" : "toggle" }
}

/// The view picker (`v`, §2): the six views with their digit, then
/// "Visão geral" without one. A digit picks at once.
public struct P2ViewPicker: Equatable, Sendable {
    public enum Row: Equatable, Sendable {
        case view(P2ViewID)
        case overview
    }

    public var query = ""
    /// `/` started a query: j / k / q are text even while it is empty.
    public var typing = false
    public var cursor = 0

    public init(on view: P2ViewID) { cursor = view.digit - 1 }

    public static let all: [Row] = P2ViewID.allCases.map(Row.view) + [.overview]

    public static func label(_ r: Row) -> String {
        switch r {
        case let .view(v): return L("projects2.view." + v.rawValue)
        case .overview: return L("projects2.view.overview")
        }
    }

    /// The rows the query keeps (folded case and accents), in order.
    public var rows: [Row] {
        let q = Self.fold(query).split(whereSeparator: \.isWhitespace)
        guard !q.isEmpty else { return Self.all }
        return Self.all.filter { r in let l = Self.fold(Self.label(r)); return q.allSatisfy { l.contains($0) } }
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}

/// Refused keys (§3.1), one counter per zone: the zone shakes when its
/// counter moves.
public struct P2Refusal: Equatable, Sendable {
    public var body = 0
    public var panel = 0
}
