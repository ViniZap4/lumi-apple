import Foundation

// The property rows of a note (SPEC-PROPRIEDADES §7) and their writes
// (§4): built-in issue fields first in their order, then the other keys in
// file order; one edit is one op (`issue.set` for a built-in, else
// `note.meta.set`), one changeset, one undo unit.

/// One property row.
public struct PropRow: Identifiable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var desc: PropDesc
    /// The value in the frontmatter (nil: the key is absent).
    public var value: JV?
    /// A built-in issue field (written through `issue.set`).
    public var builtin: Bool
    public var id: String { key }

    public init(key: String, label: String, desc: PropDesc, value: JV?, builtin: Bool) {
        self.key = key
        self.label = label
        self.desc = desc
        self.value = value
        self.builtin = builtin
    }

    public static func == (a: PropRow, b: PropRow) -> Bool {
        a.key == b.key && a.label == b.label && a.desc == b.desc && a.builtin == b.builtin
            && (a.value ?? .null).jsonEqual(b.value ?? .null)
    }

    /// The op that writes this property (§4, Props.route): built-in rows
    /// exist only on issues.
    public var route: Props.Route { Props.route(key, issue: builtin) }

    /// No value (absent, null, "" or an empty list): shows `—`.
    public var isEmpty: Bool {
        guard let v = value else { return true }
        switch v.kind {
        case .null: return true
        case .str: return v.s.str.trimmingCharacters(in: .whitespaces).isEmpty
        case .arr: return v.arr.isEmpty
        default: return false
        }
    }

    /// The value as chips / strings (a scalar is one).
    public var strings: [String] { PropValues.asList(value) }
}

/// What an editor hands back.
public enum PropInput: Equatable, Sendable {
    /// Clear (unset the key).
    case clear
    case text(String)
    case list([String])
    case bool(Bool)
}

/// The value a write sends, or why it cannot.
public enum PropWriteValue: Equatable {
    case value(JV)
    case unset
    case invalid

    public static func == (a: PropWriteValue, b: PropWriteValue) -> Bool {
        switch (a, b) {
        case let (.value(x), .value(y)): return x.jsonEqual(y)
        case (.unset, .unset), (.invalid, .invalid): return true
        default: return false
        }
    }
}

public enum PropValues {
    /// A value as a list of strings (chips).
    public static func asList(_ v: JV?) -> [String] {
        guard let v else { return [] }
        if v.isArr { return v.arr.compactMap { Props.scalar($0) }.filter { !$0.isEmpty } }
        if let s = Props.scalar(v), !s.isEmpty { return [s] }
        return []
    }

    /// The value an editor writes for a type (§4); `.unset` clears.
    public static func write(_ d: PropDesc, _ input: PropInput, builtin: Bool = false) -> PropWriteValue {
        let items: [String]
        switch input {
        case .clear: return .unset
        case let .bool(b): return d.type == .checkbox ? .value(.bool(b)) : .value(.str(b ? "true" : "false"))
        case let .text(s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return .unset }
            items = [t]
        case let .list(l):
            items = l.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if items.isEmpty { return .unset }
        }
        switch d.type {
        case .checkbox:
            return .value(.bool(items[0].lowercased() == "true"))
        case .number:
            guard let n = Double(items[0].replacingOccurrences(of: ",", with: ".")), n.isFinite else { return .invalid }
            return .value(.num(n))
        case .tags:
            let xs = items.flatMap { $0.split(separator: ",").map(String.init) }
                .map { var x = $0.trimmingCharacters(in: .whitespaces); while x.hasPrefix("#") { x.removeFirst() }; return x }
                .filter { !$0.isEmpty }
            return xs.isEmpty ? .unset : .value(.strs(dedupe(xs).map { GS($0) }))
        case .list, .multiselect:
            return .value(.strs(dedupe(items).map { GS($0) }))
        case .person:
            let one = { (x: String) -> String in
                let u = String(x.drop(while: { $0 == "@" })).trimmingCharacters(in: .whitespaces)
                return builtin ? u : "@" + u
            }
            if d.multi { return .value(.strs(dedupe(items.map(one)).map { GS($0) })) }
            return .value(.str(GS(one(items[0]))))
        case .note:
            if d.multi { return .value(.strs(dedupe(items).map { GS($0) })) }
            return .value(.str(GS(items[0])))
        default:
            return .value(.str(GS(items[0])))
        }
    }

    /// The value an editor writes for a row (§4): the username for a person
    /// field `issue.set` writes, `@user` for other person keys; the inline
    /// text of a key with no value and no type yet typed by Props.coerce (§9).
    public static func write(_ row: PropRow, _ input: PropInput) -> PropWriteValue {
        if row.isEmpty, row.desc.source == "default", case let .text(s) = input {
            let v = Props.coerce(s)
            if v.isStr, v.s.str.isEmpty { return .unset }
            return .value(v)
        }
        return write(row.desc, input, builtin: row.route == .issueSet)
    }

    static func dedupe(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The op that writes one property (§4, PropRow.route): a built-in issue
    /// field `issue.set` takes through it (lists as `{add, remove}` deltas so
    /// concurrent adds both survive), every other key through `note.meta.set`.
    public static func call(path: String, row: PropRow, _ w: PropWriteValue) -> ProjectVerbCall? {
        let viaIssue = row.route == .issueSet
        switch w {
        case .invalid: return nil
        case .unset:
            if viaIssue {
                return ProjectVerbCall(op: "issue.set", args: .obj(["issue": .str(GS(path)), "field": .str(GS(row.key)), "value": .null]))
            }
            return ProjectVerbCall(op: "note.meta.set", note: path, args: .obj(["unset": .strs([GS(row.key)])]))
        case let .value(v):
            if viaIssue {
                var value = v
                if ["labels", "projects"].contains(row.key), v.isArr {
                    let old = asList(row.value)
                    let new = asList(v)
                    let fold = { (s: String) in s.lowercased() }
                    let add = new.filter { n in !old.contains { fold($0) == fold(n) } }
                    let remove = old.filter { o in !new.contains { fold($0) == fold(o) } }
                    value = .obj(["add": .strs(add.map { GS($0) }), "remove": .strs(remove.map { GS($0) })])
                }
                return ProjectVerbCall(op: "issue.set", args: .obj(["issue": .str(GS(path)), "field": .str(GS(row.key)), "value": value]))
            }
            return ProjectVerbCall(op: "note.meta.set", note: path, args: .obj(["set": .obj(pairs: [(GS(row.key), v)])]))
        }
    }

    /// The book's values for one key (most used first), for list / select suggestions.
    public static func valuesUsed(_ key: String, _ metas: [JV?]) -> [String] {
        var n: [String: Int] = [:]
        for m in metas { for s in asList(m?[GS(key)]) { n[s, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedCompare($1.key) == .orderedAscending }.map(\.key)
    }

    /// A raw value shown read-only (flow YAML-like JSON).
    public static func rawText(_ v: JV?) -> String { v.map { $0.description } ?? "" }
}

public enum PropRows {
    /// The label of a key: built-ins and well-known keys localized, the
    /// others as written.
    public static func label(_ key: String) -> String {
        switch key {
        case "status", "type", "priority", "assignee", "projects", "parent", "cycle", "release", "est", "due", "labels", "remind", "recurrence":
            return L("projects2.field." + key)
        case "start", "target", "tags", "aliases", "end", "scheduled", "date", "epic", "cssclasses":
            return L("props.field." + key)
        default:
            return key
        }
    }

    /// The rows of a note: built-in issue fields first (every one, empty
    /// ones too: the rail is where they are set), then the other keys in
    /// file order. Hidden keys never show, nor an issue's `links` (its
    /// "Vínculos" section, IssueLinksPanel).
    public static func rows(_ fm: JV?, ctx: PropCtx) -> [PropRow] {
        var out: [PropRow] = []
        var seen = Set<String>()
        if ctx.issue {
            for k in Props.issueFieldOrder {
                let v = fm?[GS(k)]
                out.append(PropRow(key: k, label: label(k), desc: Props.resolve(k, v, ctx), value: v, builtin: true))
                seen.insert(k)
            }
        }
        for kv in fm?.obj ?? [] {
            let k = kv.k.str
            guard !seen.contains(k) else { continue }
            seen.insert(k)
            let d = Props.resolve(k, kv.v, ctx)
            // an issue's links have their own section (SPEC-PROJECTS §3.4)
            if d.type == .hidden || d.type == .links { continue }
            out.append(PropRow(key: k, label: label(k), desc: d, value: kv.v, builtin: false))
        }
        return out
    }

    /// The key box of `a` (§9): on an issue `links` first (its own paste
    /// box, `PropRoute` → `issue.link`, so an issue's first link is added
    /// from here: the empty section never shows), then schema keys missing
    /// on the note, then keys used in the book (most used first), never
    /// hidden or present ones.
    public static func addSuggestions(present: Set<String>, schema: JV?, bookKeys: [String: Int], issue: Bool = false) -> [String] {
        var out: [String] = []
        var seen = present
        if issue {
            out.append(IssueLinks.key)
            seen.insert(IssueLinks.key)
        }
        for kv in schema?.obj ?? [] where !seen.contains(kv.k.str) {
            out.append(kv.k.str)
            seen.insert(kv.k.str)
        }
        for (k, _) in bookKeys.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }) where !seen.contains(k) {
            if !canAdd(k) { continue }
            out.append(k)
            seen.insert(k)
        }
        return out
    }

    /// A new key typed in the add box is usable (`note.meta.set` accepts it
    /// and it is not hidden; `lumi-*` hides by prefix, `lumi_*` / `lumi.*`
    /// are not writable, `luminance` is a user key like any other).
    public static func canAdd(_ key: String) -> Bool {
        Props.writable(key) && Props.resolve(key, nil, PropCtx()).type != .hidden
    }

    /// The display name of a note path (its file stem).
    public static func noteName(_ path: String) -> String {
        var base = String(path[(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex)...])
        if base.lowercased().hasSuffix(".md") { base.removeLast(3) }
        return base
    }
}

// MARK: - the date picker grid (§9)

/// The date picker's keyboard over a month grid: `h`/`l` a day, `j`/`k` a
/// week, `H`/`L` a month, `t` today. Pure; the view draws it.
public struct PropDateGrid: Equatable, Sendable {
    /// The day under the keyboard (a day number, Ops.dayNumber).
    public var cursor: Int
    public let today: Int

    public init(value: String?, today: String) {
        let t = Ops.dayNumber(GS(today)) ?? 0
        self.today = t
        let v = value.flatMap { Ops.dayNumber(GS(String($0.prefix(10)))) }
        cursor = v ?? t
    }

    public var cursorString: String { Ops.dayString(cursor).str }

    /// (year, month) of the cursor.
    public var month: (Int, Int) {
        let s = cursorString
        return (Int(s.prefix(4)) ?? 0, Int(s.dropFirst(5).prefix(2)) ?? 1)
    }

    /// The weeks of the cursor's month, Sunday first; nil pads.
    public var weeks: [[Int?]] {
        let (y, m) = month
        guard let first = Ops.dayNumber(GS(String(format: "%04d-%02d-01", y, m))) else { return [] }
        let (ny, nm) = m == 12 ? (y + 1, 1) : (y, m + 1)
        let next = Ops.dayNumber(GS(String(format: "%04d-%02d-01", ny, nm))) ?? first + 31
        var cells: [Int?] = Array(repeating: nil, count: Ops.weekday(ofDay: first))
        cells += (first..<next).map { Optional($0) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    /// Day of month of a day number.
    public static func dayOfMonth(_ n: Int) -> Int { Int(Ops.dayString(n).str.suffix(2)) ?? 0 }

    public enum Outcome: Equatable { case moved, pick(String), clear, ignored }

    /// One key of the grid.
    public mutating func key(_ k: String) -> Outcome {
        switch k {
        case "h", "<Left>": cursor -= 1
        case "l", "<Right>": cursor += 1
        case "j", "<Down>": cursor += 7
        case "k", "<Up>": cursor -= 7
        case "H": shiftMonth(-1)
        case "L": shiftMonth(1)
        case "t": cursor = today
        case "<CR>": return .pick(cursorString)
        case "x": return .clear
        default: return .ignored
        }
        return .moved
    }

    mutating func shiftMonth(_ d: Int) {
        cursor = Ops.addMonthsClamped(cursor, d)
    }
}

// MARK: - the rows' keyboard (§9)

/// `j`/`k` walk the rows, `Enter`/`e` edit, `a` adds, `d d` removes, `Esc`
/// leaves. Pure; the host runs the outcome.
public struct PropRowKeys: Equatable, Sendable {
    public var cursor = 0
    var pendingD = false

    public init(cursor: Int = 0) { self.cursor = cursor }

    public enum Outcome: Equatable { case moved, edit(Int), add, remove(Int), leave, pending, ignored }

    public mutating func key(_ k: String, count: Int) -> Outcome {
        if pendingD {
            pendingD = false
            if k == "d" { return count > 0 ? .remove(min(cursor, count - 1)) : .ignored }
        }
        switch k {
        case "j", "<Down>":
            guard count > 0 else { return .ignored }
            cursor = min(cursor + 1, count - 1)
            return .moved
        case "k", "<Up>":
            cursor = max(0, cursor - 1)
            return .moved
        case "<CR>", "e": return count > 0 ? .edit(min(cursor, count - 1)) : .ignored
        case "a": return .add
        case "d": pendingD = true; return .pending
        case "<Esc>", "q": return .leave
        default: return .ignored
        }
    }
}

// MARK: - display (§7)

public enum PropDisplay {
    /// A row's value as one line of text ("" when empty): `@user`, `#tag`,
    /// a note's name, a list joined, a raw value as JSON.
    public static func text(_ row: PropRow, notes: [String]) -> String {
        guard !row.isEmpty, let v = row.value else { return "" }
        let d = row.desc
        switch d.type {
        case .raw: return PropValues.rawText(v)
        case .checkbox: return v.isBool && v.b ? L("props.yes") : L("props.no")
        case .person: return row.strings.map { $0.hasPrefix("@") ? $0 : "@" + $0 }.joined(separator: ", ")
        case .tags: return row.strings.map { "#" + $0 }.joined(separator: " ")
        case .note: return row.strings.map { noteName($0, notes) }.joined(separator: ", ")
        default: return row.strings.joined(separator: ", ")
        }
    }

    /// A note reference's display name: the resolved note's stem, else the
    /// written name (a wikilink or a markdown link unwrapped).
    public static func noteName(_ raw: String, _ notes: [String]) -> String {
        if let p = Props.noteRef(raw, notes) { return PropRows.noteName(p) }
        var t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[["), t.hasSuffix("]]") { t = String(t.dropFirst(2).dropLast(2)) }
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") { t = String(t[t.index(after: t.startIndex)..<close]) }
        if let bar = t.firstIndex(of: "|") { t = String(t[..<bar]) }
        if let hash = t.firstIndex(of: "#") { t = String(t[..<hash]) }
        return PropRows.noteName(t)
    }
}
