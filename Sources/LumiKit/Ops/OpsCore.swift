import Foundation

// core.go: errors, ctx, plans, hashing, generated ids, args decoding.

/// The planners' namespace. Every Go function of `go/ops` is ported as a
/// static member of `Ops` (same name), so the port reads 1:1 against the
/// reference and never clashes with the rest of LumiKit.
public enum Ops {
    // Error codes (SPEC-OPS §6).
    public static let errInvalidArgs: GS = "invalid_args"
    public static let errWrongKind: GS = "wrong_kind"
    public static let errStaleAddress: GS = "stale_address"
    public static let errAmbiguous: GS = "ambiguous"
    public static let errUnparseable: GS = "unparseable"
    public static let errNotFound: GS = "not_found"
    public static let errConflict: GS = "conflict"
    public static let errUnknownOp: GS = "unknown_op"
    public static let errImmutable: GS = "immutable_key"

    public static let frontmatterExternal: GS = "external"
    public static let frontmatterInline: GS = "inline"
}

/// A planner failure (or an executor error decoded from the wire). A
/// failed plan never yields edits.
public struct OpError: Error, CustomStringConvertible, @unchecked Sendable {
    public var code: String
    /// Technical English message (never shown, never parsed).
    public var message: String
    /// `details` (`fresh` for stale/ambiguous addresses).
    public var details: JV?
    /// pt-BR message for people; defaults to the executor's table.
    public var messagePT: String

    public init(code: String, message: String = "", details: JV? = nil, messagePT: String? = nil) {
        self.code = code
        self.message = message
        self.details = details
        self.messagePT = messagePT ?? OpError.messagePT(for: code)
    }

    public var description: String { "\(code): \(message)" }

    /// The message for people in the UI language: pt-BR is `messagePT`
    /// (the server's or the executor table's); English is the catalog's
    /// copy for the code (`errors.op.<code>`, else the generic one).
    public var localizedMessage: String {
        if L10n.current == .ptBR { return messagePT }
        let key = "errors.op.\(code)"
        return L10n.has(key, in: .en) ? L10n.tr(key) : L10n.tr("errors.op.internal")
    }

    /// `details.fresh`, when the error carries a fresh read.
    public var fresh: JV? { details?.get("fresh") }

    /// The executor's pt-BR messages (server `opMessagePT`, never parsed).
    public static func messagePT(for code: String) -> String {
        switch code {
        case "invalid_args": return "Argumentos inválidos para a operação."
        case "immutable_key": return "Esta chave do cabeçalho não pode ser alterada."
        case "wrong_kind": return "Esta operação não se aplica a este tipo de nota."
        case "unknown_op": return "Operação desconhecida."
        case "stale_address": return "O alvo mudou desde a última leitura. Leia de novo."
        case "ambiguous": return "O endereço aponta para mais de um alvo. Leia de novo."
        case "conflict": return "Já existe algo com esse nome ou caminho."
        case "unparseable": return "Não foi possível interpretar o conteúdo desta nota."
        case "not_found": return "Nota não encontrada."
        case "lineage_changed": return "A nota foi recriada desde a última leitura."
        case "forbidden": return "Você não tem permissão para esta operação."
        case "mirror_read_only": return "Este livro é um espelho somente leitura."
        case "sealed_client_only": return "Livro selado: faça a operação no aplicativo."
        case "needs_confirmation": return "Esta operação precisa de confirmação."
        case "idempotency_mismatch": return "Esta chave de idempotência já foi usada com outro pedido."
        case "rate_limited": return "Muitas operações seguidas. Tente de novo em instantes."
        case "crdt_unavailable": return "Sincronização indisponível neste servidor."
        case "offline": return "Sem conexão com o servidor."
        default: return "Erro interno."
        }
    }
}

extension Ops {
    /// `errf(code, format, a...)`
    static func errf(_ code: GS, _ message: String) -> OpError {
        OpError(code: code.str, message: message)
    }
}

/// Planning context (SPEC-OPS §4.2). A class, like Go's `*Ctx`: planners
/// advance `idn` as they generate ids.
public final class OpCtx: @unchecked Sendable {
    /// markdown | board | canvas
    public var kind: GS
    /// external (default) | inline
    public var frontmatter: GS
    /// The note's frontmatter in external mode (a JSON object), or nil.
    public var meta: JV?
    /// Local date YYYY-MM-DD.
    public var today: GS
    /// Seed for generated ids.
    public var seed: GS
    /// ✅/➕ stamps (nil: on for `lumi: sprint`).
    public var stamp: Bool?
    /// The note path.
    public var path: GS
    /// How planners write links to notes (card.promote): "markdown"
    /// (default) or "wiki". Clients pass their `link_format`.
    public var linkStyle: GS = ""
    /// The book's daily-note setting (daily.open, agenda.read;
    /// SPEC-DATES §5). nil = `DailyConfig.default`.
    public var daily: DailyConfig?
    /// The `note.move` calls with `relink: own` that already ran in the same
    /// request, in order (SPEC-OPS §7.8). Whoever plans several in a row sets
    /// it; it never comes from args.
    public var moved: [(from: GS, to: GS)] = []
    /// The wall clock in the book's zone, `YYYY-MM-DDTHH:MM[:SS]` (a zone
    /// suffix is ignored): {{time}} in templates. "" = no clock.
    public var now: GS = ""
    /// The book's name ({{book}}).
    public var book: GS = ""
    /// The book setting `templates` (nil = folder "Modelos").
    public var templates: TemplatesConfig?
    /// The book's folder rules (SPEC-TEMPLATES §3).
    public var rules: [FolderRule] = []
    /// The template note a single-note op names (template.insert).
    public var template: TemplateNote?
    /// The book's projects v2 settings (SPEC-PROJECTS-V2 §9); nil on a
    /// model-1 book.
    public var p2: P2Config?
    /// The book's status registry (SPEC-PROJECTS §2). Empty = defaults.
    public var taskStatuses: [TaskStatus] = [] {
        didSet { statusSetCache = nil }
    }
    // Quadro vivo (SPEC-QUADRO-VIVO §14; core.go Ctx). `author` is the
    // session's username (comment.* writes it), `agent` is true for ai:*
    // origins. `flowPolicy` is issues.flow_policy ("" = free; planners
    // enforce only block). `follow` is the issue's resolved follow rule
    // (nil = the book default; `.off` = follow: false). `trail` is
    // issues.trail (nil = true). `commentsHeading` is comments.heading.
    // `tz` is the book's IANA zone (`ctx.now` rendered in it).
    public var author: GS = ""
    public var agent = false
    public var flowPolicy: GS = ""
    public var follow: QVFollowRule?
    public var trail: Bool?
    public var commentsHeading: GS = ""
    public var tz: GS = ""
    var statusSetCache: StatusSet?
    var idn = 0
    /// The note's whole text in inline mode (its frontmatter stands in for
    /// meta in stampOn).
    var text: GS = ""

    public init(kind: GS = "", frontmatter: GS = "", meta: JV? = nil, today: GS = "", seed: GS = "",
                stamp: Bool? = nil, path: GS = "", linkStyle: GS = "") {
        self.linkStyle = linkStyle
        self.kind = kind
        self.frontmatter = frontmatter
        self.meta = meta
        self.today = today
        self.seed = seed
        self.stamp = stamp
        self.path = path
    }

    /// A copy (Go passes Ctx by value into Run).
    public func copy() -> OpCtx {
        let c = OpCtx(kind: kind, frontmatter: frontmatter, meta: meta, today: today, seed: seed, stamp: stamp, path: path,
                      linkStyle: linkStyle)
        c.daily = daily
        c.moved = moved
        c.now = now
        c.book = book
        c.templates = templates
        c.rules = rules
        c.template = template
        c.taskStatuses = taskStatuses
        c.p2 = p2
        c.author = author
        c.agent = agent
        c.flowPolicy = flowPolicy
        c.follow = follow
        c.trail = trail
        c.commentsHeading = commentsHeading
        c.tz = tz
        c.idn = idn
        c.text = text
        return c
    }

    /// Decode a vector's / request's ctx object.
    public static func from(_ v: JV?) -> OpCtx {
        let c = OpCtx()
        guard let v, v.isObj else { return c }
        c.kind = v["kind"]?.strOr("") ?? ""
        c.frontmatter = v["frontmatter"]?.strOr("") ?? ""
        if let m = v["meta"], m.isObj { c.meta = m }
        c.today = v["today"]?.strOr("") ?? ""
        c.seed = v["seed"]?.strOr("") ?? ""
        if let s = v["stamp"], s.isBool { c.stamp = s.b }
        c.path = v["path"]?.strOr("") ?? ""
        c.linkStyle = v["link_style"]?.strOr("") ?? ""
        if let d = v["daily"], d.isObj { c.daily = DailyConfig.from(d) }
        c.moved = (v["moved"]?.arr ?? []).map { ($0["from"]?.strOr("") ?? "", $0["to"]?.strOr("") ?? "") }
        c.now = v["now"]?.strOr("") ?? ""
        c.book = v["book"]?.strOr("") ?? ""
        c.templates = TemplatesConfig.from(v["templates"])
        c.rules = FolderRule.list(v["rules"])
        c.template = TemplateNote.from(v["template"])
        c.taskStatuses = TaskStatus.list(v["task_statuses"])
        if v["projects"]?.isObj == true || v["issue_statuses"]?.isArr == true || v["issue_types"]?.isArr == true {
            c.p2 = P2Config.from(json: v)
        }
        c.author = v["author"]?.strOr("") ?? ""
        if let a = v["agent"], a.isBool { c.agent = a.b }
        c.flowPolicy = v["flow_policy"]?.strOr("") ?? ""
        if let f = v["follow"], !f.isNull { c.follow = QVFollowRule.from(f) }
        if let t = v["trail"], t.isBool { c.trail = t.b }
        c.commentsHeading = v["comments_heading"]?.strOr("") ?? ""
        c.tz = v["tz"]?.strOr("") ?? ""
        return c
    }

    var inline: Bool { frontmatter == Ops.frontmatterInline }

    /// `^(YYYY-MM-DD)[T ](HH):(MM)(?::(SS))?` (templates.go reCtxNow).
    static let reCtxNow = GoRegexp(#"^(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?"#)

    var stampOn: Bool {
        if let stamp { return stamp }
        var m = meta
        if m == nil && inline && !text.isEmpty { m = Ops.readFrontmatter(text) } // the note's own frontmatter
        return m?["lumi"]?.strOr("") == "sprint"
    }

    /// ctx with stamps on: a recurring item entering DONE is always
    /// stamped ✅ (SPEC-DATES §3.4), whatever stamp says.
    func stamped() -> OpCtx {
        if stampOn { return self }
        let c = copy()
        c.stamp = true
        return c
    }

    var todayDate: GS {
        if !today.isEmpty { return today }
        if let m = OpCtx.reCtxNow.find(now), Ops.isoDate(m[1]) { return m[1] }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return GS(f.string(from: Date()))
    }

    /// A deterministic 6-char base36 `^id`.
    func nextBlockID() -> GS {
        idn += 1
        var h = Ops.fnv1a32(seed + "#" + GoStr.itoa(idn))
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
        var out = [UInt8](repeating: 0, count: 6)
        for i in stride(from: 5, through: 0, by: -1) {
            out[i] = digits[Int(h % 36)]
            h /= 36
        }
        return GS(bytes: out)
    }

    /// A deterministic 16-hex canvas id.
    func nextCanvasID() -> GS {
        idn += 1
        let n = GoStr.itoa(idn)
        return GoStr.hex8(Ops.fnv1a32(seed + "#" + n)) + GoStr.hex8(Ops.fnv1a32(seed + "@" + n))
    }
}

/// A frontmatter change (per-key last-writer-wins).
public final class MetaPatch: @unchecked Sendable {
    /// key → value (a JSON object; empty when nothing is set).
    public var sets: JV
    public var unset: [GS]

    public init(set: JV = .emptyObj(), unset: [GS] = []) {
        self.sets = set
        self.unset = unset
    }

    public var isEmpty: Bool { sets.obj.isEmpty && unset.isEmpty }

    /// Wire form (`set`/`unset` omitted when empty).
    public var jv: JV {
        let o = JV.emptyObj()
        if !sets.obj.isEmpty { o.set("set", sets) }
        if !unset.isEmpty { o.set("unset", .strs(unset)) }
        return o
    }

    public static func from(_ v: JV?) -> MetaPatch? {
        guard let v, v.isObj else { return nil }
        let p = MetaPatch()
        if let s = v["set"], s.isObj { p.sets = s }
        if let u = v["unset"], u.isArr { p.unset = u.arr.map(\.s) }
        return p
    }
}

/// A planner's output in byte offsets.
public final class Plan {
    public var edits: [OpEdit]
    public var result: JV?
    public var meta: MetaPatch?
    public init(edits: [OpEdit] = [], result: JV? = nil, meta: MetaPatch? = nil) {
        self.edits = edits
        self.result = result
        self.meta = meta
    }
}

/// A plan in wire form (UTF-16) with its inverse.
public struct OpOutput: @unchecked Sendable {
    public var edits: [WireEdit]
    public var inverse: [WireEdit]
    public var result: JV?
    public var meta: MetaPatch?
    public var metaInverse: MetaPatch?
}

// MARK: - Multi-note shapes (multi.go)

/// One note handed to a multi-note planner.
public struct NoteIn: @unchecked Sendable {
    public var text: GS
    public var kind: GS
    /// External-mode frontmatter (JSON object) or nil.
    public var meta: JV?
    public init(text: GS, kind: GS = "", meta: JV? = nil) {
        self.text = text
        self.kind = kind
        self.meta = meta
    }
}

/// The notes a multi-note planner reads and the paths of the book.
public final class MultiIn: @unchecked Sendable {
    public var notes: [GS: NoteIn]
    public var paths: [GS]
    public init(notes: [GS: NoteIn] = [:], paths: [GS] = []) {
        self.notes = notes
        self.paths = paths
    }
}

/// One note's part of a multi plan, in wire form.
public struct OpStep: @unchecked Sendable {
    public var note: GS
    public var create: Bool
    /// note.move: the note's file is renamed to this path; the edits apply
    /// to its text whatever its path.
    public var moveTo: GS = ""
    public var kind: GS
    public var edits: [WireEdit]
    public var inverse: [WireEdit]
    public var meta: MetaPatch?
    public var metaInverse: MetaPatch?

    public var jv: JV {
        let o = JV.emptyObj()
        o.set("note", .str(note))
        if create { o.set("create", .bool(true)) }
        if !moveTo.isEmpty { o.set("move_to", .str(moveTo)) }
        if !kind.isEmpty { o.set("kind", .str(kind)) }
        o.set("edits", .arr(edits.map(\.jv)))
        o.set("inverse", .arr(inverse.map(\.jv)))
        if let meta { o.set("meta", meta.jv) }
        if let metaInverse { o.set("meta_inverse", metaInverse.jv) }
        return o
    }
}

public struct MultiOutput: @unchecked Sendable {
    public var steps: [OpStep]
    public var result: JV?
}

/// A planner's step before wire conversion.
public struct RawStep {
    var note: GS
    var create = false
    var kind: GS = ""
    /// The text the edits apply to ("" for a create).
    var text: GS = ""
    var edits: [OpEdit] = []
    var meta: MetaPatch?
    /// Current meta, for the inverse (nil: the note's).
    var cur: JV?
    /// note.move: the new path.
    var moveTo: GS = ""
}

// MARK: - Hashing, ids, small helpers

extension Ops {
    /// 32-bit FNV-1a of s's UTF-8 bytes.
    public static func fnv1a32(_ s: GS) -> UInt32 {
        var h: UInt32 = 2166136261
        for c in s.b {
            h ^= UInt32(c)
            h = h &* 16777619
        }
        return h
    }

    /// The address hash: FNV-1a 32 as 8 lowercase hex digits.
    public static func hash(_ s: GS) -> GS { GoStr.hex8(fnv1a32(s)) }

    /// The n-th (1-based) `^id` a plan with this seed generates.
    public static func blockID(_ seed: GS, _ n: Int) -> GS {
        let c = OpCtx(seed: seed)
        c.idn = n - 1
        return c.nextBlockID()
    }

    /// The n-th (1-based) canvas id a plan with this seed generates.
    public static func canvasID(_ seed: GS, _ n: Int) -> GS {
        let c = OpCtx(seed: seed)
        c.idn = n - 1
        return c.nextCanvasID()
    }

    /// Collapse line breaks to spaces and trim.
    static func oneLine(_ s: GS) -> GS {
        GoStr.trimSpace(GoStr.replacer([("\r\n", " "), ("\r", " "), ("\n", " ")], s))
    }

    /// The line containing offset i: [start, contentEnd) and next.
    static func lineAt(_ t: GS, _ i: Int) -> (start: Int, cEnd: Int, next: Int) {
        let start = GoStr.lastIndexByte(t, 0x0A, before: i) + 1
        var next = t.count
        let nl = GoStr.indexByte(t, 0x0A, from: i)
        if nl >= 0 { next = nl + 1 }
        var cEnd = next
        if cEnd > start && t.b[cEnd - 1] == 0x0A { cEnd -= 1 }
        if cEnd > start && t.b[cEnd - 1] == 0x0D { cEnd -= 1 }
        return (start, cEnd, next)
    }

    static func eolOf(_ t: GS) -> GS { GoStr.contains(t, "\r\n") ? "\r\n" : "\n" }

    /// `time.Parse("2006-01-02", s) == nil`
    static func isoDate(_ s: GS) -> Bool { parseISODate(s) != nil }

    /// (year, month, day) of a strict YYYY-MM-DD date.
    static func parseISODate(_ s: GS) -> (Int, Int, Int)? {
        guard s.count == 10, s[4] == ch("-"), s[7] == ch("-") else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? {
            var n = 0
            for i in a..<b {
                let c = s[i]
                guard c >= 0x30 && c <= 0x39 else { return nil }
                n = n * 10 + Int(c - 0x30)
            }
            return n
        }
        guard let y = num(0, 4), let m = num(5, 7), let d = num(8, 10) else { return nil }
        guard m >= 1 && m <= 12, d >= 1 else { return nil }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
        guard d <= days else { return nil }
        return (y, m, d)
    }
}

// MARK: - Args decoding (encoding/json with DisallowUnknownFields)

/// A decoded args object with Go `encoding/json` semantics: unknown keys
/// and type mismatches are `invalid_args`; missing or null values give
/// Go zero values (or nil for pointer fields, the `opt…` accessors).
struct OpArgs {
    let v: JV

    /// `decodeArgs(raw, &struct)`: raw nil → `{}`.
    init(_ raw: JV?, _ allowed: [GS]) throws {
        let r = raw ?? .emptyObj()
        if r.isNull {
            v = .emptyObj()
            return
        }
        guard r.isObj else { throw Ops.errf(Ops.errInvalidArgs, "args: expected an object") }
        for k in r.keys where !allowed.contains(k) {
            throw Ops.errf(Ops.errInvalidArgs, "args: json: unknown field \"\(k)\"")
        }
        v = r
    }

    /// Wrap an object without checking fields (custom decoders).
    init(unchecked v: JV) { self.v = v }

    func present(_ k: GS) -> Bool { if let x = v[k] { return !x.isNull } else { return false } }

    /// `json.RawMessage` field: nil when absent; JSON null stays `.null`.
    func raw(_ k: GS) -> JV? { v[k] }

    static func bad(_ k: GS, _ want: String) -> OpError {
        Ops.errf(Ops.errInvalidArgs, "args: json: cannot unmarshal into field \(k) of type \(want)")
    }

    func str(_ k: GS) throws -> GS { try optStr(k) ?? GS() }

    func optStr(_ k: GS) throws -> GS? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isStr else { throw Self.bad(k, "string") }
        return x.s
    }

    func int(_ k: GS) throws -> Int { try optInt(k) ?? 0 }

    func optInt(_ k: GS) throws -> Int? {
        guard let x = v[k], !x.isNull else { return nil }
        return try Self.asInt(x, k)
    }

    static func asInt(_ x: JV, _ k: GS) throws -> Int {
        guard x.isNum else { throw bad(k, "int") }
        if let lit = x.lit, GoStr.containsAny(lit, ".eE") { throw bad(k, "int") }
        guard x.n == x.n.rounded(), Swift.abs(x.n) < 9.2e18 else { throw bad(k, "int") }
        return Int(x.n)
    }

    func double(_ k: GS) throws -> Double { try optDouble(k) ?? 0 }

    func optDouble(_ k: GS) throws -> Double? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isNum else { throw Self.bad(k, "float64") }
        return x.n
    }

    func bool(_ k: GS) throws -> Bool { try optBool(k) ?? false }

    func optBool(_ k: GS) throws -> Bool? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isBool else { throw Self.bad(k, "bool") }
        return x.b
    }

    /// `[]string`: nil when absent or null.
    func strList(_ k: GS) throws -> [GS]? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isArr else { throw Self.bad(k, "[]string") }
        return try x.arr.map { e in
            if e.isNull { return GS() }
            guard e.isStr else { throw Self.bad(k, "[]string") }
            return e.s
        }
    }

    /// A nested struct (pointer field): nil when absent or null.
    func obj(_ k: GS, _ allowed: [GS]) throws -> OpArgs? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isObj else { throw Self.bad(k, "object") }
        return try OpArgs(x, allowed)
    }

    /// A `map[string]T` field as the raw object (nil when absent/null).
    func map(_ k: GS) throws -> JV? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isObj else { throw Self.bad(k, "map") }
        return x
    }

    /// A list of objects (`[]struct`), each checked against `allowed`.
    func objList(_ k: GS, _ allowed: [GS]) throws -> [OpArgs]? {
        guard let x = v[k], !x.isNull else { return nil }
        guard x.isArr else { throw Self.bad(k, "[]object") }
        return try x.arr.map { e in
            if e.isNull { return OpArgs(unchecked: .emptyObj()) }
            guard e.isObj else { throw Self.bad(k, "object") }
            return try OpArgs(e, allowed)
        }
    }
}
