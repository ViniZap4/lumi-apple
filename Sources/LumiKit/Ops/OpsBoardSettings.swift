import Foundation

// boardsettings.go: `board.settings.set`, one key of the Obsidian Kanban
// settings block (`%% kanban:settings ```{…}``` %%`), SPEC-OPS §7.5. The
// block is the plugin's own JSON, so only allow-listed keys are written,
// and only the edited key's bytes change: other keys, their order,
// unknown keys and the file's JSON style are preserved byte for byte.

extension Ops {
    /// One allow-listed settings key: its JSON type and the value an
    /// absent key means (setting the default on an absent key is a no-op;
    /// on a present key it is written explicitly).
    struct BoardSetting {
        enum Kind { case boolean, number, string }
        let kind: Kind
        let def: JV
    }

    /// The allow-list (owner decision 2026-12-03). Keys are the Obsidian
    /// Kanban plugin's own names, so Obsidian honours them too.
    static let boardSettingKeys: [GS: BoardSetting] = [
        // Show the `- [ ]` box on cards. Absent/false = hidden; done is
        // the `**Complete**` lane.
        "show-checkboxes": BoardSetting(kind: .boolean, def: .bool(false)),
    ]

    /// The allow-listed keys (sorted).
    public static func boardSettingKeyNames() -> [String] {
        boardSettingKeys.keys.sorted(by: <).map(\.str)
    }

    /// The board's settings object, or nil when the block is absent or
    /// holds no JSON object.
    static func boardSettings(_ b: Board) -> JV? {
        guard let (o, c) = settingsObject(b), let v = try? JSONText.parse(b.text.s(o, c)), v.isObj else { return nil }
        return v
    }

    /// Whether the board's settings turn the card checkbox on
    /// (`"show-checkboxes": true`). Hidden by default.
    public static func showCheckboxes(_ text: String) -> Bool {
        guard let v = boardSettings(parseKanban(GS(text)))?["show-checkboxes"], v.isBool else { return false }
        return v.b
    }

    /// [o, c) of the JSON object inside the settings block: the first `{`
    /// through the last `}` of its inner lines.
    static func settingsObject(_ b: Board) -> (Int, Int)? {
        guard b.settings.0 >= 0 else { return nil }
        let t = b.text
        let innerStart = lineAt(t, b.settings.0).next
        var innerEnd = b.settings.1
        guard innerStart < innerEnd else { return nil }
        // The last line is the closing `%%` (or the last line of the file).
        let ls = lineAt(t, Swift.max(innerStart, innerEnd - 1)).start
        if ls > innerStart { innerEnd = ls }
        let inner = t.s(innerStart, innerEnd)
        let oi = GoStr.indexByte(inner, ch("{")), ci = GoStr.lastIndexByte(inner, ch("}"))
        guard oi >= 0, ci > oi else { return nil }
        return (innerStart + oi, innerStart + ci + 1)
    }

    /// One top-level member of an object, offsets relative to it.
    struct JSONMember {
        let keyStart: Int, valStart: Int, valEnd: Int
        let key: GS
    }

    /// The members of a valid JSON object text.
    static func objectMembers(_ s: GS) -> [JSONMember]? {
        var i = skipJSONSpace(s, 0)
        guard i < s.count, s[i] == ch("{") else { return nil }
        i = skipJSONSpace(s, i + 1)
        var out: [JSONMember] = []
        if i < s.count && s[i] == ch("}") { return out }
        while i < s.count {
            let ks = i
            guard let ke = scanJSONString(s, i), let kv = try? JSONText.parse(s.s(ks, ke)), kv.isStr else { return nil }
            i = skipJSONSpace(s, ke)
            guard i < s.count, s[i] == ch(":") else { return nil }
            let vs = skipJSONSpace(s, i + 1)
            guard let ve = scanJSONValue(s, vs) else { return nil }
            out.append(JSONMember(keyStart: ks, valStart: vs, valEnd: ve, key: kv.s))
            i = skipJSONSpace(s, ve)
            if i < s.count && s[i] == ch(",") {
                i = skipJSONSpace(s, i + 1)
                continue
            }
            if i < s.count && s[i] == ch("}") { return out }
            return nil
        }
        return nil
    }

    static func skipJSONSpace(_ s: GS, _ i0: Int) -> Int {
        var i = i0
        while i < s.count, s[i] == ch(" ") || s[i] == ch("\t") || s[i] == ch("\n") || s[i] == ch("\r") { i += 1 }
        return i
    }

    /// The offset after the string starting at s[i].
    static func scanJSONString(_ s: GS, _ i: Int) -> Int? {
        guard i < s.count, s[i] == ch("\"") else { return nil }
        var j = i + 1
        while j < s.count {
            if s[j] == ch("\\") {
                j += 2
                continue
            }
            if s[j] == ch("\"") { return j + 1 }
            j += 1
        }
        return nil
    }

    /// The offset after the value starting at s[i].
    static func scanJSONValue(_ s: GS, _ i: Int) -> Int? {
        guard i < s.count else { return nil }
        switch s[i] {
        case ch("\""):
            return scanJSONString(s, i)
        case ch("{"), ch("["):
            var depth = 0
            var j = i
            while j < s.count {
                switch s[j] {
                case ch("\""):
                    guard let e = scanJSONString(s, j) else { return nil }
                    j = e
                    continue
                case ch("{"), ch("["):
                    depth += 1
                case ch("}"), ch("]"):
                    depth -= 1
                    if depth == 0 { return j + 1 }
                default:
                    break
                }
                j += 1
            }
            return nil
        default:
            let stops: GS = ",}] \t\r\n"
            var j = i
            while j < s.count, GoStr.indexByte(stops, s[j]) < 0 { j += 1 }
            return j > i ? j : nil
        }
    }

    /// The value's JSON literal (bool, number, string; `JSON.stringify`).
    static func jsonLiteral(_ v: JV) -> GS { JSONText.stringify(v, indent: "") }

    static func planBoardSettingsSet(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["key", "value"])
        let key = try a.str("key")
        guard let spec = boardSettingKeys[key] else {
            throw errf(errInvalidArgs, "key \(JSONText.goQuote(key).str) is not an allowed board setting (allowed: \(boardSettingKeyNames().joined(separator: ", ")))")
        }
        guard let v = a.raw("value") else { throw errf(errInvalidArgs, "value is required") }
        let typed: Bool
        let tname: String
        switch spec.kind {
        case .boolean: typed = v.isBool; tname = "boolean"
        case .number: typed = v.isNum; tname = "number"
        case .string: typed = v.isStr; tname = "string"
        }
        guard typed else { throw errf(errInvalidArgs, "\(key.str) takes a \(tname)") }
        let b = try needBoard(text, ctx)
        let plan = Plan(result: .obj(["key": .str(key), "value": v.clone()]))
        let lit = jsonLiteral(v)
        let t = b.text
        let eol = b.eol
        let isDefault = v.jsonEqual(spec.def)

        guard b.settings.0 >= 0 else {
            if isDefault { return plan }
            let format: GS = b.format.isEmpty ? "board" : b.format
            let obj: GS = "{\"kanban-plugin\":" + jsonLiteral(.str(format)) + "," + jsonLiteral(.str(key)) + ":" + lit + "}"
            var pre: GS = ""
            if t.isEmpty || GoStr.hasSuffix(t, eol + eol) {
            } else if GoStr.hasSuffix(t, "\n") {
                pre = eol
            } else {
                pre = eol + eol
            }
            let post: GS = GoStr.hasSuffix(t, "\n") ? eol : ""
            let block = pre + "%% kanban:settings" + eol + "```" + eol + obj + eol + "```" + eol + "%%" + post
            plan.edits = [OpEdit(t.count, t.count, block)]
            return plan
        }

        guard let (o, c) = settingsObject(b), (try? JSONText.parse(t.s(o, c))) != nil else {
            throw errf(errUnparseable, "the kanban:settings block holds no JSON object")
        }
        let obj = t.s(o, c)
        guard let ms = objectMembers(obj) else {
            throw errf(errUnparseable, "the kanban:settings block holds no JSON object")
        }
        // JSON.parse keeps the last duplicate: that is the effective one.
        if let m = ms.last(where: { $0.key == key }) {
            let curText = obj.s(m.valStart, m.valEnd)
            if let cur = try? JSONText.parse(curText), cur.kind == v.kind, cur.jsonEqual(v) { return plan }
            if let e = OpsEdits.diffRange(curText, lit, o + m.valStart) { plan.edits = [e] }
            return plan
        }
        if isDefault { return plan }
        guard let last = ms.last else {
            plan.edits = [OpEdit(o + 1, o + 1, jsonLiteral(.str(key)) + ":" + lit)]
            return plan
        }
        // Copy the file's style from its last member: the whitespace
        // before its key (after `{` or `,`) and its key/value separator.
        let lead0 = obj.s(0, last.keyStart)
        let trimmed = GoStr.trimRight(lead0, " \t\r\n")
        let lead = lead0.s(trimmed.count, lead0.count)
        let ke = scanJSONString(obj, last.keyStart) ?? last.keyStart
        let colon = obj.s(ke, last.valStart)
        let at = o + last.valEnd
        plan.edits = [OpEdit(at, at, "," + lead + jsonLiteral(.str(key)) + colon + lit)]
        return plan
    }
}
