import Foundation

// Typed properties (docs/SPEC-PROPRIEDADES.md): which editor a frontmatter
// key gets (`PropResolve`: built-in issue fields, the book's `properties:`
// schema, well-known keys, inference from the value), how a note
// reference reads (`noteRef`) and how a typed date reads
// (`parseDateInput`). Pure; a port of lumi-spec go/ops/props.go held to
// spec/vectors/props (PropsVectorTests).

/// The property types (§1).
public enum PropType: String, CaseIterable, Sendable {
    case text, number, date, datetime, checkbox, list, tags, select, multiselect, person, note, status
    /// An issue's external links (SPEC-PROJECTS §3.4): built-in only, written by `issue.link.*`.
    case links
    /// A map or a nested value: shown read-only as YAML.
    case raw
    /// Never a row (identity, op-owned or structural).
    case hidden

    /// The types a schema may name.
    public static let schemaTypes: Set<PropType> = [.text, .number, .date, .datetime, .checkbox, .list, .tags, .select, .multiselect, .person, .note]

    /// A value of this type is a list of strings (chips).
    public func isList(multi: Bool) -> Bool {
        switch self {
        case .list, .tags, .multiselect: return true
        case .person, .note: return multi
        default: return false
        }
    }
}

/// The resolved type of one key.
public struct PropDesc: Equatable, Sendable {
    public var type: PropType
    /// A list of persons or notes (multiselect, list and tags are lists by type).
    public var multi = false
    /// builtin | schema | known | inferred | default.
    public var source: String
    /// A select's fixed set (schema), or `registry:<name>`.
    public var options: [String] = []
    /// Shown, never edited here (a raw value, a key outside the writable set).
    public var readonly = false

    public init(type: PropType, multi: Bool = false, source: String = "", options: [String] = [], readonly: Bool = false) {
        self.type = type
        self.multi = multi
        self.source = source
        self.options = options
        self.readonly = readonly
    }

    /// The value is a list of strings (chips).
    public var isList: Bool { type.isList(multi: multi) }
    /// The registry the options come from (`issue_statuses`, `issue_types`, `priority`), if any.
    public var registry: String? {
        options.first.flatMap { $0.hasPrefix("registry:") ? String($0.dropFirst(9)) : nil }
    }
}

/// What resolution reads.
public struct PropCtx: Sendable {
    /// The note is an issue (`lumi: issue`).
    public var issue: Bool
    /// The book settings' `properties:` (nil when absent).
    public var schema: JV?
    /// The book's note paths (book-relative, `.md` kept).
    public var notes: [String]

    public init(issue: Bool = false, schema: JV? = nil, notes: [String] = []) {
        self.issue = issue
        self.schema = schema
        self.notes = notes
    }
}

public enum Props {
    /// Keys that never show as property rows.
    public static let hiddenKeys: Set<String> = [
        "id", "title", "lumi", "key", "rank", "trail", "closed_at", "released_at", "released_key", "created_at", "updated_at", "scope",
        "filter", "rules", "legacy", "legacy_key", "legacy_workflow", "kanban-plugin", "columns", "workflow", "cadence",
        "lumi-wip", "lumi-view", "lumi-flow",
    ]

    /// The built-in fields of an issue (SPEC-PROJECTS-V2 §3, `issue.set`).
    public static let issueFields: [String: PropDesc] = [
        "status": PropDesc(type: .status, options: ["registry:issue_statuses"]),
        "type": PropDesc(type: .select, options: ["registry:issue_types"]),
        "priority": PropDesc(type: .select, options: ["registry:priority"]),
        "assignee": PropDesc(type: .person),
        "start": PropDesc(type: .date),
        "due": PropDesc(type: .date),
        "target": PropDesc(type: .date),
        "labels": PropDesc(type: .tags),
        "parent": PropDesc(type: .note),
        "epic": PropDesc(type: .note),
        "cycle": PropDesc(type: .note),
        "release": PropDesc(type: .note),
        "projects": PropDesc(type: .note, multi: true),
        "est": PropDesc(type: .number),
        "links": PropDesc(type: .links),
    ]

    /// The built-in issue fields in display order (§7).
    public static let issueFieldOrder = ["status", "type", "priority", "assignee", "projects", "parent", "cycle", "release", "est", "start", "due", "labels"]

    /// The op that writes a property (§4).
    public enum Route: String, Sendable {
        case issueSet = "issue.set"
        case metaSet = "note.meta.set"
        /// `issue.link.add` / `issue.link.remove`, one op per link (SPEC-PROJECTS §3.4).
        case issueLink = "issue.link"
    }

    /// The built-in issue fields `issue.set` writes (projects.model 2).
    /// `target` and `epic` resolve as built-ins but belong to model 1
    /// (issue.set refuses them): they are frontmatter keys.
    static let issueSetFields: Set<String> = ["status", "type", "priority", "assignee", "start", "due", "labels", "parent", "cycle", "release", "projects", "est"]

    /// PropRoute: `issue.set` for the built-in fields it takes on an issue,
    /// `note.meta.set` for every other key.
    public static func route(_ key: String, issue: Bool) -> Route {
        if issue && issueSetFields.contains(key) { return .issueSet }
        if issue && key == IssueLinks.key { return .issueLink }
        return .metaSet
    }

    static let reNumber = GoRegexp(#"^-?(?:0|[1-9]\d{0,14})(?:[.,]\d{1,15})?$"#)

    /// PropCoerce: the inline text of a key with no value and no type yet
    /// (§9), typed as inference reads it (§2.5): `true` / `false` a bool,
    /// a number (`,` read as `.`) a number, anything else the trimmed text.
    public static func coerce(_ s: String) -> JV {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "true" || t == "false" { return .bool(t == "true") }
        if reNumber.matches(GS(t)), let n = Double(t.replacingOccurrences(of: ",", with: ".")) { return .num(n) }
        return .str(GS(t))
    }

    /// Built-ins that cannot be unset (`d d` refuses, §9).
    public static let requiredIssueFields: Set<String> = ["title", "type", "status", "projects"]

    static let knownKeys: [String: PropDesc] = [
        "tags": PropDesc(type: .tags),
        "aliases": PropDesc(type: .list),
        "cssclasses": PropDesc(type: .list),
        "remind": PropDesc(type: .datetime),
        "recurrence": PropDesc(type: .text),
    ]

    static let knownDateKeys: Set<String> = ["due", "start", "end", "scheduled", "date", "target"]

    /// A key `note.meta.set` writes (the allow-list or a user property key).
    public static func writable(_ key: String) -> Bool {
        Ops.metaKeys.contains(GS(key)) || Ops.userPropKey(GS(key))
    }

    // MARK: resolve

    /// A key's type: built-in issue field > schema > known key > inference > text.
    public static func resolve(_ key: String, _ v: JV?, _ c: PropCtx) -> PropDesc {
        if hiddenKeys.contains(key) || key.lowercased().hasPrefix("lumi-") {
            return PropDesc(type: .hidden, source: "builtin")
        }
        let ro = !writable(key)
        func mark(_ d: PropDesc) -> PropDesc {
            var d = d
            if ro || d.type == .raw { d.readonly = true }
            return d
        }
        if c.issue, var d = issueFields[key] {
            d.source = "builtin"
            return mark(d)
        }
        if var d = schemaDesc(c.schema, key) {
            d.source = "schema"
            return mark(d)
        }
        if var d = knownKeys[key] {
            d.source = "known"
            return mark(d)
        }
        if knownDateKeys.contains(key) {
            var d = PropDesc(type: .date, source: "known")
            if let v, v.isStr, !Ops.parseISODateTime(GS(v.s.str.trimmingCharacters(in: .whitespacesAndNewlines))).1.isEmpty {
                d.type = .datetime
            }
            return mark(d)
        }
        return mark(infer(v, c.notes))
    }

    /// One schema entry: `key: <type>` or `key: {type, options?, multi?}`;
    /// an unknown type or a malformed entry is ignored.
    static func schemaDesc(_ schema: JV?, _ key: String) -> PropDesc? {
        guard let raw = schema?[GS(key)] else { return nil }
        var d: PropDesc
        switch raw.kind {
        case .str:
            guard let t = PropType(rawValue: raw.s.str) else { return nil }
            d = PropDesc(type: t)
        case .obj:
            let ts = raw["type"]?.isStr == true ? raw["type"]!.s.str : ""
            guard let t = PropType(rawValue: ts) else { return nil }
            d = PropDesc(type: t)
            if let m = raw["multi"], m.isBool, t == .person || t == .note { d.multi = m.b }
            if let o = raw["options"], o.isArr, [.select, .multiselect, .list].contains(t) {
                d.options = o.arr.compactMap { scalar($0) }.filter { !$0.isEmpty }
            }
        default:
            return nil
        }
        return PropType.schemaTypes.contains(d.type) ? d : nil
    }

    static func isPerson(_ s: String) -> Bool {
        guard s.hasPrefix("@"), s.count > 1 else { return false }
        return s.dropFirst().unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.-".unicodeScalars.contains($0)) }
    }

    /// Types a value with no schema entry.
    public static func infer(_ v: JV?, _ notes: [String]) -> PropDesc {
        var d = PropDesc(type: .text, source: "inferred")
        guard let v else { d.source = "default"; return d }
        switch v.kind {
        case .null:
            d.source = "default"
        case .bool:
            d.type = .checkbox
        case .num:
            d.type = .number
        case .str:
            d.type = inferString(v.s.str, notes)
            if d.type == .text { d.source = "default" }
        case .arr:
            d.type = .list
            if v.arr.isEmpty { return d }
            func all(_ f: (String) -> Bool) -> Bool { v.arr.allSatisfy { $0.isStr && f($0.s.str) } }
            if all({ isPerson($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                d.type = .person
                d.multi = true
            } else if all({ noteRef($0, notes) != nil && refLike($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                d.type = .note
                d.multi = true
            }
            if v.arr.contains(where: { scalar($0) == nil }) {
                d.type = .raw
                d.multi = false
            }
        case .obj:
            d.type = .raw
        }
        return d
    }

    static func inferString(_ s: String, _ notes: [String]) -> PropType {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .text }
        if Ops.validDate(GS(t)) { return .date }
        let (dd, hm) = Ops.parseISODateTime(GS(t))
        if !dd.isEmpty, !hm.isEmpty { return .datetime }
        if isPerson(t) { return .person }
        if refLike(t), noteRef(t, notes) != nil { return .note }
        return .text
    }

    /// Inference reads a value as a note only when it is written like one.
    static func refLike(_ s: String) -> Bool {
        s.contains("/") || s.lowercased().hasSuffix(".md") || reRefMD.matches(GS(s)) || reRefWiki.matches(GS(s))
    }

    /// A scalar as a string (Go `propScalar`); nil for lists, maps and null.
    public static func scalar(_ v: JV) -> String? {
        switch v.kind {
        case .str: return v.s.str
        case .bool: return v.b ? "true" : "false"
        case .num:
            if v.n == v.n.rounded(.towardZero), abs(v.n) < 1e15 { return String(Int64(v.n)) }
            return String(v.n)
        default: return nil
        }
    }

    // MARK: note references (§6)

    static let reRefMD = GoRegexp(#"^\[[^\]]*\]\((?:<([^>]+)>|([^)\s]+))\)$"#)
    static let reRefWiki = GoRegexp(#"^\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|[^\]]*)?\]\]$"#)

    /// A property value read as a note reference: the note's book-relative
    /// path, or nil. Paths (with or without `.md`), markdown links and,
    /// read-only, wikilinks; a bare name or a wikilink resolves by its
    /// unique stem. lumi never writes the wikilink form.
    public static func noteRef(_ v: String, _ notes: [String]) -> String? {
        var s = v.trimmingCharacters(in: .whitespacesAndNewlines)
        var bare = true
        if let m = reRefMD.find(GS(s)) {
            s = m[1].str + m[2].str
            if let u = s.removingPercentEncoding { s = u }
            bare = false
        } else if let m = reRefWiki.find(GS(s)) {
            s = m[1].str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.hasPrefix("./") { s.removeFirst(2) }
        if s.hasPrefix("/") { s.removeFirst() }
        if s.isEmpty { return nil }
        let has = Set(notes)
        if has.contains(s) { return s }
        if !s.lowercased().hasSuffix(".md"), has.contains(s + ".md") { return s + ".md" }
        if !bare || s.contains("/") { return nil }
        var stem = s.lowercased()
        if stem.hasSuffix(".md") { stem.removeLast(3) }
        var found: String?
        for n in notes {
            var base = String(n[(n.lastIndex(of: "/").map { n.index(after: $0) } ?? n.startIndex)...]).lowercased()
            if base.hasSuffix(".md") { base.removeLast(3) }
            if base == stem {
                if found != nil { return nil } // ambiguous
                found = n
            }
        }
        return found
    }

    // MARK: typed dates (§8)

    static let reRel = GoRegexp(#"^([+-])(\d{1,3})(d|w|s|sem)?$"#)
    static let reDM = GoRegexp(#"^(\d{1,2})/(\d{1,2})(?:/(\d{2}|\d{4}))?$"#)
    static let reTime = GoRegexp(#"^(.*?)\s*(?:^|\s|às\s|as\s|at\s)(\d{1,2}:\d{2})$"#)

    /// 0 = Sunday … 6 = Saturday.
    static let weekdays: [String: Int] = [
        "dom": 0, "domingo": 0, "sun": 0, "sunday": 0,
        "seg": 1, "segunda": 1, "segunda-feira": 1, "mon": 1, "monday": 1,
        "ter": 2, "terça": 2, "terca": 2, "terça-feira": 2, "terca-feira": 2, "tue": 2, "tues": 2, "tuesday": 2,
        "qua": 3, "quarta": 3, "quarta-feira": 3, "wed": 3, "wednesday": 3,
        "qui": 4, "quinta": 4, "quinta-feira": 4, "thu": 4, "thur": 4, "thurs": 4, "thursday": 4,
        "sex": 5, "sexta": 5, "sexta-feira": 5, "fri": 5, "friday": 5,
        "sáb": 6, "sab": 6, "sábado": 6, "sabado": 6, "sat": 6, "saturday": 6,
    ]

    /// What a person types in a date (or, `withTime`, datetime) property,
    /// relative to `today` (YYYY-MM-DD): `YYYY-MM-DD`, `YYYY-MM-DDTHH:MM`,
    /// or nil (refused).
    public static func parseDateInput(_ input: String, today: String, withTime: Bool = false) -> String? {
        var s = input.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        if s.isEmpty || !Ops.validDate(GS(today)) { return nil }
        let (d0, hm0) = Ops.parseISODateTime(GS(input.trimmingCharacters(in: .whitespacesAndNewlines)))
        if !d0.isEmpty {
            if hm0.isEmpty { return d0.str }
            return withTime ? d0.str + "T" + hm0.str : nil
        }
        var hm = ""
        if let m = reTime.find(GS(s)) {
            guard let t = Ops.normTime(m[2]) else { return nil }
            hm = t.str
            s = m[1].str.trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in [" às", " as", " at"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { s = "hoje" }
        }
        if !hm.isEmpty && !withTime { return nil }
        guard let d = dateWord(s, today: today) else { return nil }
        return hm.isEmpty ? d : d + "T" + hm
    }

    static func dateWord(_ s: String, today: String) -> String? {
        guard let t0 = Ops.dayNumber(GS(today)) else { return nil }
        func day(_ n: Int) -> String { Ops.dayString(n).str }
        switch s {
        case "hoje", "today", "hj": return day(t0)
        case "amanhã", "amanha", "tomorrow": return day(t0 + 1)
        case "ontem", "yesterday": return day(t0 - 1)
        default: break
        }
        if let wd = weekdays[s] {
            var n = (wd - Ops.weekday(ofDay: t0) + 7) % 7
            if n == 0 { n = 7 }
            return day(t0 + n)
        }
        if let m = reRel.find(GS(s)), var n = Int(m[2].str) {
            if ["w", "s", "sem"].contains(m[3].str) { n *= 7 }
            if m[1].str == "-" { n = -n }
            return day(t0 + n)
        }
        if let m = reDM.find(GS(s)) {
            var y = Int(Ops.dayString(t0).str.prefix(4)) ?? 0
            if !m[3].isEmpty {
                y = Int(m[3].str) ?? 0
                if m[3].count == 2 { y += 2000 }
            }
            guard let dd = Int(m[1].str), let mm = Int(m[2].str) else { return nil }
            let v = String(y) + "-" + Ops.pad2(mm).str + "-" + Ops.pad2(dd).str
            if v.count == 10, Ops.validDate(GS(v)) { return v }
        }
        return nil
    }
}
