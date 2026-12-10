import Foundation

// Note-board flow (docs/SPEC-QUADRO-VIVO.md §2.2): the lumi-only
// `lumi-flow` frontmatter key groups lanes into steps and declares
// transitions, the policy, follow rules and lane tones. The Obsidian file
// stays linear; lumi never reorders lanes for the flow.
//
//   lumi-flow:
//     steps: [ [Backlog], [A fazer], [Fazendo], [Revisão, Reprovado], [Concluído] ]
//     to: {Revisão: [Concluído, Reprovado], Reprovado: [Fazendo]}
//     policy: free
//     follow: {started: Fazendo, all_done: Concluído}
//
// The canonical writer puts one space inside the outer brackets of
// `steps`, so the text never contains `[[` or `]]` (never a wikilink).
// Port of lumi-spec go/ops/boardflow.go.

/// A value of the flow YAML reader: nil (null), String, [Any?] or [String: Any?].
typealias QVYAMLValue = Any?

public struct QVBoardFlow: Equatable, Sendable {
    public var steps: [[String]]
    public var to: [String: [String]]
    /// "" when absent (free).
    public var policy: String
    /// trigger (started | all_done | reopened) → lane title (nil = disabled).
    public var follow: [String: String?]
    public var tones: [String: String]

    public init(steps: [[String]], to: [String: [String]] = [:], policy: String = "", follow: [String: String?] = [:],
                tones: [String: String] = [:]) {
        self.steps = steps; self.to = to; self.policy = policy; self.follow = follow; self.tones = tones
    }

    /// The frontmatter key.
    public static let key = "lumi-flow"
    static let maxBytes = 2048

    /// The SPEC-CORES-TIPOS §2 stored-tone grammar (hex and free tokens refused).
    static let reTone = GoRegexp(#"^(ink|muted)$|^(primary|secondary|accent|success|warning|danger|info)(-strong)?$|^[1-6]$"#)

    // MARK: read

    /// `lumi-flow` of a whole board file, validated against the board's
    /// lanes (titles in file order). (nil, "") when absent; nil plus a
    /// warning when it does not validate (the board opens as plain columns:
    /// "Fluxo inválido: abrindo como colunas").
    public static func read(_ text: String, lanes: [String]) -> (flow: QVBoardFlow?, warning: String) {
        read(GS(text), lanes: lanes as [String]?)
    }

    static func read(_ text: GS, lanes: [String]?) -> (flow: QVBoardFlow?, warning: String) {
        let b = Ops.findFrontmatter(text)
        if !b.ok { return (nil, "") }
        for k in Ops.fmKeys(text, b) where k.key == GS(key) {
            guard let v = parseBlock(text.s(k.start, k.end).str) else { return (nil, "lumi-flow is not valid YAML") }
            do { return (try normalize(v, lanes: lanes), "") } catch let e as OpError { return (nil, e.message) } catch { return (nil, "\(error)") }
        }
        return (nil, "")
    }

    /// A `lumi-flow:` block: sub-keys one level deeper, each an inline flow
    /// value or (for maps) a nested block of `k: v` lines.
    static func parseBlock(_ block: String) -> [String: QVYAMLValue]? {
        var trimmed = block
        while let l = trimmed.last, l == "\n" || l == "\r" || l == "\r\n" { trimmed.removeLast() }
        let lines = trimmed.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let head = lines[0]
        if let i = head.firstIndex(of: ":") {
            let rest = head[head.index(after: i)...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                guard let v = parseValue(rest), let m = v as? [String: QVYAMLValue] else { return nil }
                return m
            }
        }
        var out: [String: QVYAMLValue] = [:]
        var cur = ""
        var sub: [String: QVYAMLValue]?
        var base = -1
        func flush() { if let s = sub, !cur.isEmpty { out[cur] = s } }
        for l in lines.dropFirst() {
            let t = l.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
            if t.isEmpty || t.hasPrefix("#") { continue }
            let ind = l.prefix { $0 == " " || $0 == "\t" }.count
            if base < 0 { base = ind }
            guard let (k, v) = splitKey(t) else { return nil }
            if ind == base {
                flush()
                cur = k
                sub = nil
                if v.isEmpty {
                    sub = [:]
                    out[k] = sub
                    continue
                }
                guard let pv = parseValue(v) else { return nil }
                out[k] = pv
                continue
            }
            if sub == nil || cur.isEmpty { return nil }
            guard let pv = parseValue(v) else { return nil }
            sub![k] = pv
        }
        flush()
        return out
    }

    static func splitKey(_ s: String) -> (String, String)? {
        var p = QVFlowParser(s)
        guard let k = p.scalar(":"), p.i < p.s.count, p.s[p.i] == ":" else { return nil }
        let rest = String(String.UnicodeScalarView(p.s[(p.i + 1)...])).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
        return (k, rest)
    }

    /// One YAML flow value: [..], {..}, quoted or plain scalars (null / ~ read as nil).
    /// The outer Optional is the success; the inner value may be nil (null).
    static func parseValue(_ s: String) -> QVYAMLValue? {
        var p = QVFlowParser(s.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n")))
        guard let v = p.value("") else { return nil }
        p.ws()
        return p.i == p.s.count ? .some(v) : nil
    }

    /// Validate a flow value against the board's lanes (§2.2, rules of §2.1
    /// with lanes for entries). `lanes` nil = any title.
    static func normalize(_ v: QVYAMLValue, lanes: [String]?) throws -> QVBoardFlow {
        func bad(_ m: String) -> OpError { OpError(code: "invalid_args", message: "lumi-flow: " + m) }
        guard let m = v as? [String: QVYAMLValue] else { throw bad("an object with steps") }
        let lane = Set(lanes ?? [])
        func known(_ s: String) -> Bool { lanes == nil || lane.contains(s) }
        for k in m.keys.sorted() where !["steps", "to", "policy", "follow", "tones"].contains(k) { throw bad("unknown key \"\(k)\"") }
        guard let stepsV = m["steps"] ?? nil, let steps = stepsV as? [QVYAMLValue], !steps.isEmpty else {
            throw bad("steps is a list of lane lists")
        }
        if steps.count > QVFlow.maxStep + 1 { throw bad("at most \(QVFlow.maxStep + 1) steps") }
        var f = QVBoardFlow(steps: [])
        var seen = Set<String>()
        for st in steps {
            guard let l = st as? [QVYAMLValue], !l.isEmpty, l.count <= QVFlow.maxPerStep else {
                throw bad("each step lists 1 to \(QVFlow.maxPerStep) lanes")
            }
            var row: [String] = []
            for x in l {
                guard let s = x as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw bad("a lane title is a non-empty string")
                }
                if !known(s) { throw bad("no lane \"\(s)\"") }
                if !seen.insert(s).inserted { throw bad("lane \"\(s)\" is in two steps") }
                row.append(s)
            }
            f.steps.append(row)
        }
        if let tv = m["to"] ?? nil {
            guard let tm = tv as? [String: QVYAMLValue] else { throw bad("to maps a lane to a list of lanes") }
            for (from, x) in tm.sorted(by: { $0.key < $1.key }) {
                if !known(from) { throw bad("no lane \"\(from)\"") }
                guard let l = x as? [QVYAMLValue] else { throw bad("to maps a lane to a list of lanes") }
                var dup = Set<String>()
                var targets: [String] = []
                for y in l {
                    guard let s = y as? String, known(s) else { throw bad("to: no lane \(String(describing: y))") }
                    if s == from || !dup.insert(s).inserted { throw bad("to: \"\(s)\" repeats or names itself") }
                    targets.append(s)
                }
                f.to[from] = targets
            }
        }
        if let pv = m["policy"] ?? nil {
            let s = pv as? String ?? ""
            guard [QVFlowPolicy.free, QVFlowPolicy.confirm, QVFlowPolicy.block].contains(s) else {
                throw bad("policy is free, confirm or block")
            }
            f.policy = s
        }
        if let fv = m["follow"] ?? nil {
            guard let fm = fv as? [String: QVYAMLValue] else { throw bad("follow maps started / all_done / reopened to lanes") }
            for (k, x) in fm.sorted(by: { $0.key < $1.key }) {
                guard ["started", "all_done", "reopened"].contains(k) else { throw bad("follow: unknown trigger \"\(k)\"") }
                guard let xv = x else {
                    f.follow[k] = .some(nil)
                    continue
                }
                guard let s = xv as? String, known(s) else { throw bad("follow: no lane \(xv)") }
                f.follow[k] = .some(s)
            }
        }
        if let tv = m["tones"] ?? nil {
            guard let tm = tv as? [String: QVYAMLValue] else { throw bad("tones maps a lane to a tone") }
            for (k, x) in tm.sorted(by: { $0.key < $1.key }) {
                let s = (x ?? nil) as? String ?? ""
                if !known(k) || !reTone.matches(GS(s)) { throw bad("tones: \"\(k)\" → \(String(describing: x))") }
                f.tones[k] = s
            }
        }
        if f.yaml(eol: "\n").utf8.count > maxBytes { throw bad("exceeds 2 KiB") }
        return f
    }

    /// A flow from its JSON form (board.flow.set args, external meta).
    static func fromJV(_ v: JV) -> QVYAMLValue {
        switch v.kind {
        case .null: return nil
        case .bool: return v.b
        case .num: return v.n
        case .str: return v.s.str
        case .arr: return v.arr.map { fromJV($0) } as [QVYAMLValue]
        case .obj:
            var m: [String: QVYAMLValue] = [:]
            for kv in v.obj { m[kv.k.str] = fromJV(kv.v) }
            return m
        }
    }

    // MARK: layout

    /// The board's columns: the listed steps (lanes still on the board),
    /// then every lane missing from steps as its own step, file order.
    public func columns(lanes: [String]) -> [[String]] {
        let have = Set(lanes)
        var listed = Set<String>()
        var out: [[String]] = []
        for st in steps {
            var row: [String] = []
            for l in st {
                listed.insert(l)
                if have.contains(l) { row.append(l) }
            }
            if !row.isEmpty { out.append(row) }
        }
        for l in lanes where !listed.contains(l) {
            out.append([l])
            listed.insert(l)
        }
        return out
    }

    /// The flow lowered into a registry the flow functions read: one entry
    /// per lane (id = title), its step from `columns` and its `to`.
    /// `complete` names the done lanes (**Complete** or the last lane).
    public func stages(lanes: [String], complete: Set<String>) -> [P2Status] {
        var out: [P2Status] = []
        for (i, col) in columns(lanes: lanes).enumerated() {
            for l in col {
                var s = P2Status(id: l, name: l, category: complete.contains(l) ? P2Category.done : P2Category.active)
                s.step = i
                if let t = to[l] { s.to = t }
                out.append(s)
            }
        }
        return out
    }

    /// The board's follow rule (nil without follow).
    public var rule: QVFollowRule? {
        if follow.isEmpty { return nil }
        return QVFollowRule(started: follow["started"] ?? nil, allDone: follow["all_done"] ?? nil, reopened: follow["reopened"] ?? nil)
    }

    // MARK: write

    /// A title YAML would misread, double-quoted.
    static func scalar(_ s: String) -> String {
        let special = ":#,[]{}\"'&*!|>%@`"
        if s.isEmpty || s.trimmingCharacters(in: .whitespacesAndNewlines) != s || s.contains(where: { special.contains($0) })
            || ["null", "~", "true", "false"].contains(s) || Double(s) != nil {
            return JSONText.goQuote(GS(s)).str
        }
        return s
    }

    static func list(_ l: [String]) -> String { "[" + l.map(scalar).joined(separator: ", ") + "]" }

    var order: [String] { steps.flatMap { $0 } }

    static func map(_ order: [String], _ m: [String: String]) -> String {
        var parts: [String] = []
        var done = Set<String>()
        for k in order where m[k] != nil && !done.contains(k) {
            parts.append(scalar(k) + ": " + m[k]!)
            done.insert(k)
        }
        for k in m.keys.filter({ !done.contains($0) }).sorted(by: { GS($0) < GS($1) }) {
            parts.append(scalar(k) + ": " + m[k]!)
        }
        return "{" + parts.joined(separator: ", ") + "}"
    }

    /// The canonical `lumi-flow:` block (each line ends with eol).
    public func yaml(eol: String) -> String {
        var out = Self.key + ":" + eol + "  steps: [ " + steps.map(Self.list).joined(separator: ", ") + " ]" + eol
        if !to.isEmpty { out += "  to: " + Self.map(order, to.mapValues(Self.list)) + eol }
        if !policy.isEmpty { out += "  policy: " + policy + eol }
        if !follow.isEmpty {
            out += "  follow: " + Self.map(["started", "all_done", "reopened"], follow.mapValues { $0.map(Self.scalar) ?? "null" }) + eol
        }
        if !tones.isEmpty { out += "  tones: " + Self.map(order, tones) + eol }
        return out
    }

    /// The flow as a meta value (external frontmatter mode; json.Marshal of
    /// the Go struct: empty maps and policy omitted).
    var jv: JV {
        var pairs: [(GS, JV)] = [(GS("steps"), JV.arr(steps.map { row in JV.arr(row.map { JV.str($0) }) }))]
        if !to.isEmpty { pairs.append(("to", .obj(pairs: to.keys.sorted().map { (GS($0), JV.arr(to[$0]!.map { .str($0) })) }))) }
        if !policy.isEmpty { pairs.append(("policy", .str(policy))) }
        if !follow.isEmpty {
            pairs.append(("follow", .obj(pairs: follow.keys.sorted().map { (GS($0), follow[$0]!.map { JV.str($0) } ?? .null) })))
        }
        if !tones.isEmpty { pairs.append(("tones", .obj(pairs: tones.keys.sorted().map { (GS($0), JV.str(tones[$0]!)) }))) }
        return .obj(pairs: pairs)
    }

    /// The flow after a lane rename (nil when nothing changes).
    func renamed(_ from: String, _ to: String) -> QVBoardFlow? {
        if from == to { return nil }
        func sw(_ s: String) -> String { s == from ? to : s }
        var hit = false
        var n = QVBoardFlow(steps: [], policy: policy)
        for st in steps {
            if st.contains(from) { hit = true }
            n.steps.append(st.map(sw))
        }
        for (k, v) in self.to {
            if k == from || v.contains(from) { hit = true }
            n.to[sw(k)] = v.map(sw)
        }
        for (k, v) in follow {
            if let v, v == from { hit = true }
            n.follow[k] = v.map(sw)
        }
        for (k, v) in tones {
            if k == from { hit = true }
            n.tones[sw(k)] = v
        }
        return hit ? n : nil
    }

    /// The flow after a lane delete (nil when nothing changes; `removeAll`
    /// when no step is left: the key goes).
    func without(_ lane: String) -> (flow: QVBoardFlow?, removeAll: Bool) {
        var hit = false
        var n = QVBoardFlow(steps: [], policy: policy)
        for st in steps {
            if st.contains(lane) { hit = true }
            let row = st.filter { $0 != lane }
            if !row.isEmpty { n.steps.append(row) }
        }
        for (k, v) in to {
            if k == lane {
                hit = true
                continue
            }
            if v.contains(lane) { hit = true }
            n.to[k] = v.filter { $0 != lane }
        }
        for (k, v) in follow {
            if let v, v == lane {
                hit = true
                n.follow[k] = .some(nil)
                continue
            }
            n.follow[k] = v
        }
        for (k, v) in tones {
            if k == lane {
                hit = true
                continue
            }
            n.tones[k] = v
        }
        if !hit { return (nil, false) }
        return (n, n.steps.isEmpty)
    }
}

/// The flow YAML reader (boardflow.go `flowParser`), over Unicode scalars
/// (every delimiter is ASCII).
struct QVFlowParser {
    let s: [Unicode.Scalar]
    var i = 0

    init(_ str: String) { s = Array(str.unicodeScalars) }

    mutating func ws() { while i < s.count && (s[i] == " " || s[i] == "\t") { i += 1 } }

    static func str(_ x: ArraySlice<Unicode.Scalar>) -> String { String(String.UnicodeScalarView(x)) }

    /// nil = failure; .some(nil) = a null value.
    mutating func value(_ stop: String) -> QVYAMLValue? {
        ws()
        if i >= s.count { return nil }
        switch s[i] {
        case "[":
            i += 1
            var out: [QVYAMLValue] = []
            while true {
                ws()
                if i < s.count && s[i] == "]" {
                    i += 1
                    return .some(out)
                }
                guard let v = value(",]") else { return nil }
                out.append(v)
                ws()
                if i < s.count && s[i] == "," {
                    i += 1
                    continue
                }
                if i < s.count && s[i] == "]" {
                    i += 1
                    return .some(out)
                }
                return nil
            }
        case "{":
            i += 1
            var out: [String: QVYAMLValue] = [:]
            while true {
                ws()
                if i < s.count && s[i] == "}" {
                    i += 1
                    return .some(out)
                }
                guard let k = scalar(":,}"), i < s.count, s[i] == ":" else { return nil }
                i += 1
                guard let v = value(",}") else { return nil }
                out[k] = v
                ws()
                if i < s.count && s[i] == "," {
                    i += 1
                    continue
                }
                if i < s.count && s[i] == "}" {
                    i += 1
                    return .some(out)
                }
                return nil
            }
        default:
            break
        }
        let quoted = s[i] == "\"" || s[i] == "'"
        guard let v = scalar(stop) else { return nil }
        if !quoted && (v == "null" || v == "~" || v.isEmpty) { return .some(nil) }
        return .some(v)
    }

    /// A quoted or plain scalar up to one of stop's characters.
    mutating func scalar(_ stop: String) -> String? {
        ws()
        if i >= s.count { return "" }
        let q = s[i]
        if q == "\"" {
            var j = i + 1
            while j < s.count && s[j] != "\"" {
                if s[j] == "\\" { j += 1 }
                j += 1
            }
            if j >= s.count { return nil }
            guard let v = try? JSONText.parse(GS(Self.str(s[i...j]))), v.isStr else { return nil }
            i = j + 1
            return v.s.str
        }
        if q == "'" {
            var b = String.UnicodeScalarView()
            var j = i + 1
            while true {
                if j >= s.count { return nil }
                if s[j] == "'" {
                    if j + 1 < s.count && s[j + 1] == "'" {
                        b.append("'")
                        j += 2
                        continue
                    }
                    break
                }
                b.append(s[j])
                j += 1
            }
            i = j + 1
            return String(b)
        }
        let stops = Set(stop.unicodeScalars)
        var j = i
        while j < s.count && !stops.contains(s[j]) && s[j] != "[" && s[j] != "]" && s[j] != "{" && s[j] != "}" {
            j += 1
        }
        let v = Self.str(s[i..<j]).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\u{0B}\u{0C}"))
        i = j
        return v
    }
}

extension Ops {
    static func boardLanes(_ b: Board) -> (lanes: [String], complete: Set<String>) {
        (b.lanes.map(\.title.str), Set(b.lanes.filter(\.complete).map(\.title.str)))
    }

    /// The board's valid flow (nil when absent or invalid).
    static func boardFlowOf(_ text: GS, _ b: Board, _ ctx: OpCtx) -> QVBoardFlow? {
        let lanes = boardLanes(b).lanes
        if ctx.inline { return QVBoardFlow.read(text, lanes: lanes).flow }
        guard let v = ctx.meta?[GS(QVBoardFlow.key)] else { return nil }
        return try? QVBoardFlow.normalize(QVBoardFlow.fromJV(v), lanes: lanes)
    }

    /// Write (or, with f nil, remove) lumi-flow: inline as a minimal edit of
    /// the frontmatter in the canonical form, external as a meta patch.
    static func planBoardFlowMeta(_ text: GS, _ ctx: OpCtx, _ plan: Plan, _ f: QVBoardFlow?) {
        let key = GS(QVBoardFlow.key)
        if !ctx.inline {
            let mp = plan.meta ?? MetaPatch()
            if let f {
                mp.sets.set(key, f.jv)
            } else if ctx.meta?[key] != nil {
                mp.unset.append(key)
            }
            plan.meta = mp.isEmpty ? nil : mp
            return
        }
        let b = findFrontmatter(text)
        let eol = eolOf(text)
        if !b.ok {
            if let f { plan.edits.append(OpEdit(0, 0, "---" + eol + GS(f.yaml(eol: eol.str)) + "---" + eol)) }
            return
        }
        for k in fmKeys(text, b) where k.key == key {
            let cur = text.s(k.start, k.end)
            let want = f.map { GS($0.yaml(eol: eol.str)) } ?? GS()
            if let e = OpsEdits.diffRange(cur, want, k.start) { plan.edits.append(e) }
            return
        }
        guard let f else { return }
        var at = b.bodyStart
        for l in splitLinesK(text.upTo(b.closeStart)) where l.start >= b.bodyStart && !GoStr.trimSpace(l.s).isEmpty { at = l.end }
        plan.edits.append(OpEdit(at, at, GS(f.yaml(eol: eol.str))))
    }

    /// board.flow.set {flow} — the whole object; null removes the key.
    static func planBoardFlowSet(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["flow"])
        guard let fv = a.raw("flow") else { throw errf(errInvalidArgs, "flow is required (null removes it)") }
        let b = try needBoard(text, ctx)
        let plan = Plan()
        if fv.isNull {
            planBoardFlowMeta(text, ctx, plan, nil)
            plan.result = .obj(["flow": .null])
            return plan
        }
        let lanes = boardLanes(b).lanes
        let f = try QVBoardFlow.normalize(QVBoardFlow.fromJV(fv), lanes: lanes)
        planBoardFlowMeta(text, ctx, plan, f)
        let cols: [JV] = f.columns(lanes: lanes).map { col in JV.arr(col.map { JV.str($0) }) }
        plan.result = .obj(pairs: [(GS("flow"), f.jv), (GS("columns"), JV.arr(cols))])
        return plan
    }
}
