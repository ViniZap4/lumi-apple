import Foundation

// meta.go: frontmatter (note.meta.set; SPEC-OPS §4.3). External mode
// returns a MetaPatch; inline mode lowers it into minimal edits of the
// YAML block, preserving every other key and its order.

extension Ops {
    /// The allow-list for note.meta.set.
    static let metaKeys: Set<GS> = [
        "title", "tags", "lumi", "status", "due", "start", "end",
        "goal", "capacity", "key", "owner", "assignee", "workflow",
        "lumi-wip", "lumi-view", "cadence", "kanban-plugin",
        // SPEC-DATES §1 (note dates)
        "scheduled", "date", "remind", "recurrence",
        // SPEC-PROJECTS (milestones, epics, issues, table views)
        "milestone", "epic", "sprint", "priority", "labels", "target",
        "color", "est", "columns",
        // SPEC-PROJECTS-V2 §3 (registry 1.7.0)
        "type", "projects", "parent", "rank", "cycle", "release", "closed_at", "aliases", "scope", "filter", "released_at",
        // 1.8.0: project rules (§3.6) and the retired key of a released issue (§7.1)
        "rules", "released_key",
        // 1.9.0: the stage history and the note-board flow (SPEC-QUADRO-VIVO §5, §2.2)
        "trail", "lumi-flow",
        // written only by project.migrate (SPEC-PROJECTS-V2 §9)
        "legacy", "legacy_key", "legacy_workflow",
    ]

    /// Keys an op can never change.
    static let immutableKeys: Set<GS> = ["id", "created_at"]

    /// A user property key (registry 1.11.0, SPEC-PROPRIEDADES §5): ASCII,
    /// the unquoted top-level form the frontmatter scanner finds again.
    static let reUserPropKey = GoRegexp(#"^[A-Za-z_][A-Za-z0-9_.-]{0,63}$"#)

    /// meta.go UserPropKey: outside the allow-list, matches reUserPropKey,
    /// not `lumi` / `lumi-*` / `lumi_*` / `lumi.*`, not immutable, not a key
    /// lumi derives or hides (`updated_at`, Props.hiddenKeys) and not a
    /// YAML keyword. Its value is a scalar or a flat list of scalars.
    public static func userPropKey(_ k: GS) -> Bool {
        if metaKeys.contains(k) || immutableKeys.contains(k) || Props.hiddenKeys.contains(k.str) || !reUserPropKey.matches(k) { return false }
        let l = k.str.lowercased()
        if l == "lumi" || l.hasPrefix("lumi-") || l.hasPrefix("lumi_") || l.hasPrefix("lumi.") { return false }
        switch l {
        case "true", "false", "yes", "no", "on", "off", "null", "y", "n": return false
        default: return true
        }
    }

    static func findFrontmatter(_ t: GS) -> FmBlock {
        let ls = splitLinesK(t)
        if ls.isEmpty || !reFMOpen.matches(ls[0].s) { return FmBlock(eol: eolOf(t)) }
        for j in 1..<ls.count where reFMClose.matches(ls[j].s) {
            return FmBlock(ok: true, start: 0, end: ls[j].end, bodyStart: ls[0].end, closeStart: ls[j].start, eol: eolOf(t))
        }
        return FmBlock(eol: eolOf(t))
    }

    struct FmKey {
        var key: GS
        var start: Int
        var end: Int
    }

    static let reTopKey = GoRegexp(#"^([A-Za-z0-9_][A-Za-z0-9_.-]*|"[^"]*"|'[^']*'):(?:[ \t]|$)"#)

    static func fmKeys(_ t: GS, _ b: FmBlock) -> [FmKey] {
        var out: [FmKey] = []
        for l in splitLinesK(t.upTo(b.closeStart)) {
            if l.start < b.bodyStart { continue }
            if let m = reTopKey.find(l.s) {
                out.append(FmKey(key: GoStr.trim(m[1], "\"'"), start: l.start, end: l.end))
                continue
            }
            if !out.isEmpty && (GoStr.hasPrefix(l.s, " ") || GoStr.hasPrefix(l.s, "\t") || GoStr.hasPrefix(l.s, "- ") || l.s == "-") {
                out[out.count - 1].end = l.end
            }
        }
        return out
    }

    /// Parse the simple YAML shapes lumi writes (nil when there is no block).
    public static func readFrontmatter(_ t: GS) -> JV? {
        let b = findFrontmatter(t)
        if !b.ok { return nil }
        let out = JV.emptyObj()
        for k in fmKeys(t, b) { out.set(k.key, parseYAMLValue(t.s(k.start, k.end))) }
        return out
    }

    fileprivate static func parseYAMLValue(_ block: GS) -> JV {
        let lines = GoStr.split(GoStr.replaceAll(GoStr.trimRight(block, "\r\n"), "\r\n", "\n"), "\n")
        let first = lines[0]
        let i = GoStr.index(first, ":")
        let inl = GoStr.trimSpace(first.from(i + 1))
        if !inl.isEmpty { return parseYAMLScalar(inl) }
        var list: [JV]?
        let m = JV.emptyObj()
        var order: [GS] = []
        for l in lines.dropFirst() {
            let s = GoStr.trimSpace(l)
            if s.isEmpty { continue }
            if GoStr.hasPrefix(s, "- ") || s == "-" {
                list = (list ?? []) + [parseYAMLScalar(GoStr.trimSpace(GoStr.trimPrefix(s, "-")))]
                continue
            }
            let j = GoStr.index(s, ":")
            if j > 0 {
                let k = GoStr.trim(GoStr.trimSpace(s.upTo(j)), "\"'")
                m.set(k, parseYAMLScalar(GoStr.trimSpace(s.from(j + 1))))
                order.append(k)
            }
        }
        if let list { return .arr(list) }
        if !order.isEmpty { return m }
        return .null
    }

    fileprivate static func parseYAMLScalar(_ s0: GS) -> JV {
        var s = s0
        let i = GoStr.index(s, " #")
        if i >= 0 && !GoStr.hasPrefix(s, "\"") && !GoStr.hasPrefix(s, "'") { s = GoStr.trimSpace(s.upTo(i)) }
        if s.isEmpty || s == "~" || s == "null" { return .null }
        if s == "true" { return .bool(true) }
        if s == "false" { return .bool(false) }
        if GoStr.hasPrefix(s, "\"") {
            if let v = try? JSONText.parse(s), v.isStr { return v }
            return .str(s)
        }
        if GoStr.hasPrefix(s, "'") && GoStr.hasSuffix(s, "'") && s.count >= 2 {
            return .str(GoStr.replaceAll(s.s(1, s.count - 1), "''", "'"))
        }
        if GoStr.hasPrefix(s, "[") && GoStr.hasSuffix(s, "]") {
            let inner = GoStr.trimSpace(s.s(1, s.count - 1))
            if inner.isEmpty { return .arr([]) }
            return .arr(splitFlowItems(inner).map { parseYAMLScalar(GoStr.trimSpace($0)) })
        }
        if GoStr.hasPrefix(s, "{") && GoStr.hasSuffix(s, "}") && !GoStr.hasPrefix(s, "{{") {
            // a flow map (`{Revisão: [Concluído, Reprovado]}`); anything that
            // is not `key: value` pairs stays the plain string it was
            let inner = GoStr.trimSpace(s.s(1, s.count - 1))
            let out = JV.emptyObj()
            if inner.isEmpty { return out }
            for p in splitFlowItems(inner) {
                guard let (k, v) = splitFlowPair(GoStr.trimSpace(p)) else { return .str(s) }
                out.set(k, parseYAMLScalar(v))
            }
            return out
        }
        if let f = GoStr.parseFloat(s), reYAMLNum.matches(s) { return .num(f) }
        return .str(s)
    }

    /// The inside of a flow collection split at its top-level commas:
    /// commas inside nested [..] / {..} and quoted scalars stay
    /// (`[ [A], [B, C] ]` is two items; port of spec go/ops splitFlowItems).
    static func splitFlowItems(_ s: GS) -> [GS] {
        var out: [GS] = []
        var depth = 0, start = 0
        var quote: UInt8 = 0
        var i = 0
        while i < s.count {
            let c = s[i]
            if quote != 0 {
                if c == UInt8(ascii: "\\") && quote == UInt8(ascii: "\"") && i + 1 < s.count {
                    i += 1
                } else if c == quote {
                    quote = 0
                }
            } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                if GoStr.trimSpace(s.s(start, i)).isEmpty { quote = c }
            } else if c == UInt8(ascii: "[") || c == UInt8(ascii: "{") {
                depth += 1
            } else if c == UInt8(ascii: "]") || c == UInt8(ascii: "}") {
                if depth > 0 { depth -= 1 }
            } else if c == UInt8(ascii: ","), depth == 0 {
                out.append(s.s(start, i))
                start = i + 1
            }
            i += 1
        }
        out.append(s.s(start, s.count))
        return out
    }

    /// A flow-map entry `key: value` split at its first top-level `: ` (or
    /// a trailing `:`); the key may be quoted.
    static func splitFlowPair(_ s: GS) -> (GS, GS)? {
        var quote: UInt8 = 0
        var i = 0
        while i < s.count {
            let c = s[i]
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if (c == UInt8(ascii: "\"") || c == UInt8(ascii: "'")) && i == 0 {
                quote = c
            } else if c == UInt8(ascii: "[") || c == UInt8(ascii: "{") {
                return nil
            } else if c == UInt8(ascii: ":") && (i + 1 == s.count || s[i + 1] == UInt8(ascii: " ") || s[i + 1] == UInt8(ascii: "\t")) {
                var k = GoStr.trimSpace(s.upTo(i))
                if k.isEmpty { return nil }
                let kv = parseYAMLScalar(k)
                if kv.isStr { k = kv.s }
                return (k, GoStr.trimSpace(s.s(i + 1, s.count)))
            }
            i += 1
        }
        return nil
    }

    static let reYAMLNum = GoRegexp(#"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$"#)
    static let reYAMLPlain = GoRegexp(#"^[\p{L}\p{N}_][\p{L}\p{N}_ ./()+-]*$"#)

    static func yamlString(_ s: GS) -> GS {
        // a note path (`Projetos/Web.md`, the written form of a reference,
        // SPEC-PROJECTS-V2 §3.4) is always double-quoted
        if reYAMLPlain.matches(s) && !GoStr.hasSuffix(s, " ") && !reYAMLNum.matches(s) && !isYAMLKeyword(s) && !isoDate(s)
            && !GoStr.hasSuffix(GoStr.toLower(s), ".md") {
            return s
        }
        if isoDate(s) { return s }
        // json.Marshal (HTML-safe escaping kept: the Go replacer is a no-op).
        return JSONText.goQuote(s)
    }

    /// Plain, YAML reads it as a number, a date or a word of its own.
    static func isTypedYAML(_ s: GS) -> Bool { reYAMLNum.matches(s) || isYAMLKeyword(s) || isoDate(s) }

    fileprivate static func isYAMLKeyword(_ s: GS) -> Bool {
        switch GoStr.toLower(s) {
        case "true", "false", "yes", "no", "on", "off", "null", "~", "y", "n": return true
        default: return false
        }
    }

    fileprivate static func yamlScalar(_ v: JV) -> GS? {
        switch v.kind {
        case .str: return yamlString(v.s)
        case .bool: return v.b ? "true" : "false"
        case .num: return jsNumber(v.n)
        default: return nil
        }
    }

    /// `key: value` lines (eol after each line), nil when unsupported.
    static func renderMetaKey(_ key: GS, _ v: JV, _ eol: GS) -> GS? {
        var k = key
        if !reTopKey.matches(k + ": ") { k = JSONText.goQuote(k) }
        if let s = yamlScalar(v) { return k + ": " + s + eol }
        switch v.kind {
        case .arr:
            if v.arr.isEmpty { return k + ": []" + eol }
            var out = k + ":" + eol
            for it in v.arr {
                guard let s = yamlScalar(it) else { return nil }
                out += "  - " + s + eol
            }
            return out
        case .obj:
            if v.obj.isEmpty { return k + ": {}" + eol }
            var out = k + ":" + eol
            for kv in v.obj.sorted(by: { $0.k < $1.k }) {
                guard let s = yamlScalar(kv.v) else { return nil }
                out += "  " + yamlString(kv.k) + ": " + s + eol
            }
            return out
        default:
            return nil
        }
    }

    static func validateMetaPatch(_ p: MetaPatch) throws {
        if p.sets.obj.count + p.unset.count == 0 { throw errf(errInvalidArgs, "empty meta patch") }
        if p.sets.obj.count > 64 { throw errf(errInvalidArgs, "at most 64 keys") }
        var size = 0
        // Go ranges a map in random order; check in sorted order so the
        // first error is deterministic (any error code is the same class).
        for kv in p.sets.obj.sorted(by: { $0.k < $1.k }) {
            let k = kv.k
            if immutableKeys.contains(k) { throw errf(errImmutable, "\(k) is immutable") }
            if !metaKeys.contains(k) && !userPropKey(k) { throw errf(errInvalidArgs, "key \"\(k)\" is not allowed") }
            if kv.v.isObj && !metaKeys.contains(k) { throw errf(errInvalidArgs, "unsupported value for \"\(k)\"") }
            guard let s = renderMetaKey(k, kv.v, "\n") else { throw errf(errInvalidArgs, "unsupported value for \"\(k)\"") }
            size += s.count
        }
        if size > 4096 { throw errf(errInvalidArgs, "meta values exceed 4 KB") }
        for k in p.unset {
            if immutableKeys.contains(k) { throw errf(errImmutable, "\(k) is immutable") }
            if !metaKeys.contains(k) && !userPropKey(k) { throw errf(errInvalidArgs, "key \"\(k)\" is not allowed") }
            if p.sets.has(k) { throw errf(errInvalidArgs, "key \"\(k)\" both set and unset") }
        }
    }

    /// Lower a patch into edits of t's frontmatter.
    static func planMetaInline(_ t: GS, _ p: MetaPatch) -> [OpEdit] {
        let b = findFrontmatter(t)
        let eol = b.eol
        let keys = p.sets.keys.sorted()
        if !b.ok {
            if keys.isEmpty { return [] }
            var sb: GS = "---" + eol
            for k in keys { sb += renderMetaKey(k, p.sets[k]!, eol) ?? GS() }
            sb += "---" + eol
            return [OpEdit(0, 0, sb)]
        }
        var existing: [GS: FmKey] = [:]
        for k in fmKeys(t, b) where existing[k.key] == nil { existing[k.key] = k }
        var edits: [OpEdit] = []
        var appended = GS()
        for k in keys {
            var s = renderMetaKey(k, p.sets[k]!, eol) ?? GS()
            if let ek = existing[k] {
                let cur = t.s(ek.start, ek.end)
                if !GoStr.hasSuffix(cur, "\n") { s = GoStr.trimSuffix(s, eol) }
                if let e = OpsEdits.diffRange(cur, s, ek.start) { edits.append(e) }
                continue
            }
            appended += s
        }
        for k in p.unset {
            if let ek = existing[k] { edits.append(OpEdit(ek.start, ek.end, "")) }
        }
        if !appended.isEmpty {
            var at = b.bodyStart
            for l in splitLinesK(t.upTo(b.closeStart)) where l.start >= b.bodyStart && !GoStr.trimSpace(l.s).isEmpty {
                at = l.end
            }
            edits.append(OpEdit(at, at, appended))
        }
        return (try? OpsEdits.normalize(t, mergeTouching(t, edits))) ?? []
    }

    /// The patch restoring the keys p touches to cur's values.
    static func metaInverse(_ cur: JV?, _ p: MetaPatch) -> MetaPatch {
        let inv = MetaPatch()
        for k in p.sets.keys {
            if let v = cur?[k] { inv.sets.set(k, v) } else { inv.unset.append(k) }
        }
        for k in p.unset {
            if let v = cur?[k] { inv.sets.set(k, v) }
        }
        inv.unset.sort()
        return inv
    }

    /// The note's frontmatter in either mode.
    static func currentMeta(_ t: GS, _ ctx: OpCtx) -> JV? {
        if ctx.inline { return readFrontmatter(t) }
        return ctx.meta
    }

    /// Fold a meta patch into a plan according to the mode.
    static func withMeta(_ t: GS, _ ctx: OpCtx, _ plan: Plan, _ p: MetaPatch) {
        if p.isEmpty { return }
        if ctx.inline {
            plan.edits += planMetaInline(t, p)
            return
        }
        plan.meta = p
    }
}
