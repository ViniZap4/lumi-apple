import Foundation

/// The model's tools: one per `lumi-ops/1` registry op (registry 1.5.0),
/// named by the registry's MCP alias like `lumi mcp` (SPEC-AI §1, §9), with
/// the args schema `$defs`-inlined plus the `note` selector. Built from the
/// embedded registry only, in registry order: the same bytes every run, so
/// the Anthropic prompt cache keeps hitting.
public enum AIToolCatalog {
    /// Ops the on-device model gets. Foundation Models has ~4 096 tokens
    /// for everything, so it sees a short list of the most useful ops.
    public static let compactOps: [String] = ["note.read", "search", "note.append", "task.add", "note.create"]

    /// Every registry op as a tool (registry order).
    public static let all: [AIToolSpec] = OpsRegistry.entries.map(spec)

    /// The tools for one run.
    /// - `access`: `.read` drops every write (policy `read`).
    /// - `compact`: the on-device short list.
    /// - `supported`: ops the run's executor can carry out (local books
    ///   plan in-process; a few multi-note ops are server-only).
    public static func tools(access: AIAccess, compact: Bool, supported: (String) -> Bool = { _ in true }) -> [AIToolSpec] {
        all.filter { t in
            (access == .write || t.read) && (!compact || compactOps.contains(t.op)) && supported(t.op)
        }.map { compact ? compactSpec($0) : $0 }
    }

    /// Optional args the on-device model never needs (the full catalog keeps them).
    static let compactDrop: [String: Set<String>] = [
        "note.create": ["meta", "template", "rules"],
        "task.add": ["after"],
    ]

    /// The leaner rendering for the ~4 096-token window: same required args,
    /// no per-property prose, patterns or length bounds, and the heavy
    /// optional args in `compactDrop` removed.
    static func compactSpec(_ t: AIToolSpec) -> AIToolSpec {
        guard let v = try? JV.parse(t.inputSchema), v.isObj else { return t }
        let drop = compactDrop[t.op] ?? []
        let props = JV.emptyObj()
        for (k, x) in v["properties"]?.obj ?? [] where !drop.contains(k.str) { props.set(k, strip(x)) }
        let out = JV.emptyObj()
        for (k, x) in v.obj { out.set(k, k.str == "properties" ? props : x) }
        var desc = t.description
        if let r = desc.range(of: " [lumi-ops/1") { desc = String(desc[..<r.lowerBound]) }
        if let dot = desc.range(of: ". ") { desc = String(desc[..<dot.lowerBound]) + "." }
        return AIToolSpec(name: t.name, op: t.op, description: desc, inputSchema: JSONText.stringify(out, indent: "").str,
                          read: t.read, destructive: t.destructive, scope: t.scope)
    }

    private static func strip(_ v: JV) -> JV {
        guard v.isObj else { return v }
        let out = JV.emptyObj()
        for (k, x) in v.obj where !["description", "pattern", "maxLength", "minLength"].contains(k.str) {
            out.set(k, k.str == "properties" ? strip(x) : x)
        }
        return out
    }

    public static func spec(named name: String) -> AIToolSpec? { byName[name] }
    private static let byName: [String: AIToolSpec] = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

    static func spec(_ e: OpsRegistry.Entry) -> AIToolSpec {
        let name = e.aliases.mcp.isEmpty ? e.name.replacingOccurrences(of: ".", with: "_") : e.aliases.mcp
        var d = e.summary + " [lumi-ops/1 " + e.name
        if !e.kinds.isEmpty { d += "; notes: " + e.kinds.joined(separator: ", ") }
        d += "]"
        if e.destructive { d += " Destructive: removes content; a person must approve it in lumi before it runs." }
        return AIToolSpec(name: name, op: e.name, description: d, inputSchema: inputSchema(e), read: e.read,
                          destructive: e.destructive, scope: e.scope)
    }

    /// The op's args schema with `$defs` inlined, plus `note` for
    /// note-scope ops (required first).
    static func inputSchema(_ e: OpsRegistry.Entry) -> String {
        let args = inline(resolve(e.args), depth: 0)
        let props = JV.emptyObj()
        if e.scope == "note" {
            props.set("note", .obj(["type": .str("string"), "minLength": .int(1),
                                    "description": .str("Note path inside the book, e.g. \"inbox\" or \"projetos/x.md\".")]))
        }
        // The panel is scoped to one book: no `book` selector.
        for (k, v) in args["properties"]?.obj ?? [] where k != "book" { props.set(k, v) }
        var required: [JV] = e.scope == "note" ? [.str("note")] : []
        required += (args["required"]?.arr ?? []).filter { $0.s.str != "book" }
        let out = JV.emptyObj()
        out.set("type", .str("object"))
        out.set("properties", props)
        if !required.isEmpty { out.set("required", .arr(required)) }
        out.set("additionalProperties", .bool(false))
        return JSONText.stringify(out, indent: "").str
    }

    private static func resolve(_ v: JV) -> JV {
        if let ref = v["$ref"], ref.isStr, ref.s.str.hasPrefix("#/$defs/") {
            let name = String(ref.s.str.dropFirst("#/$defs/".count))
            return OpsRegistry.document["$defs"]?[GS(name)] ?? .emptyObj()
        }
        return v
    }

    private static func inline(_ v: JV, depth: Int) -> JV {
        guard depth < 32 else { return v }
        switch v.kind {
        case .obj:
            let out = JV.emptyObj()
            if let ref = v["$ref"], ref.isStr, ref.s.str.hasPrefix("#/$defs/") {
                for (k, x) in inline(resolve(v), depth: depth + 1).obj { out.set(k, x) }
                for (k, x) in v.obj where k != "$ref" { out.set(k, inline(x, depth: depth + 1)) }
                return out
            }
            for (k, x) in v.obj { out.set(k, inline(x, depth: depth + 1)) }
            return out
        case .arr:
            return .arr(v.arr.map { inline($0, depth: depth + 1) })
        default:
            return v
        }
    }

    /// Split a tool call's input into the op args and the `note` selector.
    public static func split(_ input: String, spec: AIToolSpec) throws -> (note: String?, args: JV) {
        guard let v = try? JV.parse(input), v.isObj else {
            throw OpError(code: "invalid_args", message: "tool input is not a JSON object",
                          messagePT: "Os argumentos da ferramenta não são um objeto JSON.")
        }
        var note: String?
        if spec.scope == "note" {
            guard let n = v["note"], n.isStr, !n.s.isEmpty else {
                throw OpError(code: "invalid_args", message: "note is required", messagePT: "Falta a nota (note).")
            }
            note = n.s.str
        }
        let args = JV.emptyObj()
        for (k, x) in v.obj where k != "note" && k != "book" && k != "dry_run" { args.set(k, x) }
        return (note, args)
    }
}
