import Foundation

// canvas.go: JSON Canvas ops (SPEC-OPS §7.6; CRDT protocol §13.1). A
// canvas commit is the exact port of web-client canvas.ts commitCanvas:
// parse the current text (tolerating exactly one missing comma between
// array objects), apply a model transform, re-serialise in the file's own
// style and emit the multi-hunk line diff (DiffEdits). The ordered JSON
// model is `JV` (OpsJSON.swift).

extension Ops {
    /// The multi-line empty canvas (protocol §13.1).
    static let emptyCanvas: GS = "{\n\t\"nodes\":[],\n\t\"edges\":[]\n}"

    // MARK: - canvas model

    struct CanvasStyle {
        var pretty = false
        var indent: GS = "\t"
        var trailing = false
    }

    fileprivate static let defaultCanvasStyle = CanvasStyle(pretty: false, indent: "\t", trailing: false)

    struct CanvasData {
        var top: JV
        var nodes: [JV]
        var edges: [JV]
    }

    /// A class: the Go code hands out `*cnode` pointers into the parse.
    final class CNode {
        var id: GS
        var typ: GS
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var raw: JV
        init(id: GS, typ: GS, x: Double, y: Double, w: Double, h: Double, raw: JV) {
            self.id = id
            self.typ = typ
            self.x = x
            self.y = y
            self.w = w
            self.h = h
            self.raw = raw
        }
    }

    final class CanvasParse {
        var data = CanvasData(top: .emptyObj(), nodes: [], edges: [])
        /// Valid, de-duplicated.
        var nodes: [CNode] = []
        var ids: Set<GS> = []
        /// Valid edges.
        var edges: [JV] = []
        var style = CanvasStyle()
        var issues: [GS] = []

        func node(_ id: GS) -> CNode? {
            nodes.first { $0.id == id }
        }
    }

    /// `v.strOr(d)` on a possibly-nil value (Go nil receiver).
    static func sOr(_ v: JV?, _ d: GS = "") -> GS { v?.strOr(d) ?? d }

    fileprivate static func healMissingCommas(_ s: GS) -> (GS, Bool) {
        var stack: [UInt8] = []
        var at: [Int] = []
        let b = s.b
        var i = 0
        while i < b.count {
            let c = b[i]
            if c == ch("\"") {
                i += 1
                while i < b.count {
                    if b[i] == ch("\\") {
                        i += 1
                    } else if b[i] == ch("\"") {
                        break
                    }
                    i += 1
                }
                i += 1
                continue
            }
            switch c {
            case ch("{"), ch("["):
                stack.append(c)
            case ch("}"), ch("]"):
                if !stack.isEmpty { stack.removeLast() }
                if c == ch("}") && !stack.isEmpty && stack[stack.count - 1] == ch("[") {
                    var j = i + 1
                    while j < b.count && (b[j] == 0x20 || b[j] == 0x09 || b[j] == 0x0A || b[j] == 0x0D) { j += 1 }
                    if j < b.count && b[j] == ch("{") { at.append(i + 1) }
                }
            default:
                break
            }
            i += 1
        }
        if at.isEmpty { return (GS(), false) }
        var out = GS()
        var prev = 0
        for p in at {
            out += s.s(prev, p)
            out.append(byte: ch(","))
            prev = p
        }
        out += s.from(prev)
        return (out, true)
    }

    fileprivate static func numOr(_ v: JV?, _ d: Double) -> Double {
        if let v, v.isNum, !v.n.isInfinite, !v.n.isNaN { return v.n }
        if let v, v.isStr, let f = GoStr.parseFloat(GoStr.trimSpace(v.s)) { return f }
        return d
    }

    fileprivate static let canvasTypes: Set<GS> = ["text", "file", "link", "group"]

    static func parseCanvasText(_ text: GS) throws -> CanvasParse {
        var top: JV
        if GoStr.trimSpace(text).isEmpty {
            top = .emptyObj()
        } else {
            var parsed: JV?
            var perr: Error?
            do { parsed = try JSONText.parse(text) } catch { perr = error }
            if parsed == nil {
                let (healed, ok) = healMissingCommas(text)
                if ok {
                    do {
                        parsed = try JSONText.parse(healed)
                        perr = nil
                    } catch { perr = error }
                }
            }
            guard let v = parsed, perr == nil else {
                throw errf(errUnparseable, "invalid canvas JSON: \(perr.map { "\($0)" } ?? "")")
            }
            if !v.isObj { throw errf(errUnparseable, "a canvas must be a JSON object") }
            top = v
        }
        let p = CanvasParse()
        var rawN: [JV] = [], rawE: [JV] = []
        if let n = top.get("nodes"), n.isArr { rawN = n.arr }
        if let e = top.get("edges"), e.isArr { rawE = e.arr }
        for r in rawN {
            if !r.isObj { continue }
            guard let id = r.get("id"), id.isStr, !id.s.isEmpty, let t = r.get("type"), t.isStr, canvasTypes.contains(t.s) else {
                continue
            }
            if p.ids.contains(id.s) {
                p.issues.append("duplicate node id " + id.s)
                continue
            }
            p.ids.insert(id.s)
            p.nodes.append(CNode(id: id.s, typ: t.s, x: numOr(r.get("x"), 0), y: numOr(r.get("y"), 0),
                                 w: Swift.max(1, numOr(r.get("width"), 250)), h: Swift.max(1, numOr(r.get("height"), 60)), raw: r))
        }
        for r in rawE {
            if !r.isObj { continue }
            guard let id = r.get("id"), id.isStr, !id.s.isEmpty,
                  let f = r.get("fromNode"), f.isStr, let t = r.get("toNode"), t.isStr,
                  p.ids.contains(f.s), p.ids.contains(t.s) else { continue }
            p.edges.append(r)
        }
        p.data = CanvasData(top: top, nodes: rawN, edges: rawE)
        p.style = detectCanvasStyle(text, top)
        return p
    }

    fileprivate static func compactCanvasJSON(_ top: JV, _ s: CanvasStyle) -> GS {
        if top.obj.isEmpty { return "{}" }
        var lines: [GS] = []
        for kv in top.obj {
            let head = s.indent + JSONText.jsQuote(kv.k) + ":"
            if kv.v.isArr {
                if kv.v.arr.isEmpty {
                    lines.append(head + "[]")
                    continue
                }
                let items = kv.v.arr.map { s.indent + s.indent + JSONText.stringify($0, indent: "") }
                lines.append(head + "[\n" + GoStr.join(items, ",\n") + "\n" + s.indent + "]")
                continue
            }
            lines.append(head + JSONText.stringify(kv.v, indent: ""))
        }
        return "{\n" + GoStr.join(lines, ",\n") + "\n}"
    }

    fileprivate static func topWith(_ d: CanvasData) -> JV {
        let top = JV.emptyObj()
        let nodes = JV.arr(d.nodes)
        let edges = JV.arr(d.edges)
        for kv in d.top.obj {
            switch kv.k {
            case "nodes": top.obj.append(("nodes", nodes))
            case "edges": top.obj.append(("edges", edges))
            default: top.obj.append(kv)
            }
        }
        if !top.has("nodes") { top.obj.append(("nodes", nodes)) }
        if !top.has("edges") { top.obj.append(("edges", edges)) }
        return top
    }

    fileprivate static func serializeCanvas(_ d: CanvasData, _ s: CanvasStyle) -> GS {
        let top = topWith(d)
        var body = s.pretty ? JSONText.stringify(top, indent: s.indent) : compactCanvasJSON(top, s)
        if s.trailing { body += "\n" }
        return body
    }

    fileprivate static let reIndentProbe = GoRegexp(#"\n([ \t]+)\S"#)
    fileprivate static let reCompactProbe = GoRegexp(#"\[\s*\n[ \t]*\{""#)

    fileprivate static func detectCanvasStyle(_ text: GS, _ top: JV?) -> CanvasStyle {
        let trailing = GoStr.hasSuffix(text, "\n")
        var indent: GS = "\t"
        if let m = reIndentProbe.find(text) {
            if GoStr.hasPrefix(m[1], "\t") {
                indent = "\t"
            } else {
                indent = GoStr.replaceAll(m[1], "\t", "")
            }
        }
        if let top {
            for pretty in [false, true] {
                let s = CanvasStyle(pretty: pretty, indent: indent, trailing: trailing)
                if let n = top.get("nodes"), let e = top.get("edges"), n.isArr, e.isArr {
                    if serializeCanvas(CanvasData(top: top, nodes: n.arr, edges: e.arr), s) == text { return s }
                }
                var plain = pretty ? JSONText.stringify(top, indent: indent) : compactCanvasJSON(top, s)
                if trailing { plain += "\n" }
                if plain == text { return s }
            }
        }
        let t = GoStr.trimSpace(text)
        let pretty = !(t.isEmpty || !GoStr.contains(t, "\n") || reCompactProbe.matches(text))
        return CanvasStyle(pretty: pretty, indent: indent, trailing: trailing)
    }

    /// Re-serialise op(data) in the file's style and diff.
    static func commitCanvas(_ current: GS, _ p: CanvasParse, _ d: CanvasData) -> [OpEdit] {
        var s = p.style
        if GoStr.trimSpace(current).isEmpty { s = defaultCanvasStyle }
        return OpsEdits.diffEdits(current, serializeCanvas(d, s))
    }

    static func roundJS(_ f: Double) -> Double { (f + 0.5).rounded(.down) }

    // MARK: - canvas args

    static func needCanvas(_ text: GS, _ ctx: OpCtx) throws -> CanvasParse {
        if !ctx.kind.isEmpty && ctx.kind != "canvas" {
            throw errf(errWrongKind, "op applies to canvases, note is \(ctx.kind)")
        }
        return try parseCanvasText(text)
    }

    static func staleCanvas(_ p: CanvasParse, _ message: String) -> OpError {
        var e = errf(errStaleAddress, message)
        e.details = .obj(["fresh": readCanvas(p)])
        return e
    }

    fileprivate static let reCanvasColor = GoRegexp(#"^(?:[1-6]|#[0-9a-fA-F]{3}|#[0-9a-fA-F]{6})$"#)

    struct NodeSpec {
        var id: GS = ""
        var type: GS = ""
        var text: GS?
        var file: GS?
        var subpath: GS?
        var url: GS?
        var label: GS?
        var background: GS?
        var backgroundStyle: GS?
        var x: Double?
        var y: Double?
        var width: Double?
        var height: Double?
        var color: GS?
        var near: GS = ""
    }

    fileprivate static let nodeSpecKeys: [GS] = ["id", "type", "text", "file", "subpath", "url", "label", "background",
                                                 "backgroundStyle", "x", "y", "width", "height", "color", "near"]

    fileprivate static func decodeNodeSpec(_ raw: JV?) throws -> NodeSpec {
        let a = try OpArgs(raw, nodeSpecKeys)
        var s = NodeSpec()
        s.id = try a.str("id")
        s.type = try a.str("type")
        s.text = try a.optStr("text")
        s.file = try a.optStr("file")
        s.subpath = try a.optStr("subpath")
        s.url = try a.optStr("url")
        s.label = try a.optStr("label")
        s.background = try a.optStr("background")
        s.backgroundStyle = try a.optStr("backgroundStyle")
        s.x = try a.optDouble("x")
        s.y = try a.optDouble("y")
        s.width = try a.optDouble("width")
        s.height = try a.optDouble("height")
        s.color = try a.optStr("color")
        s.near = try a.str("near")
        return s
    }

    /// A node in canonical key order (Obsidian's).
    static func buildNode(_ s: NodeSpec, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> JV {
        let v = JV.emptyObj()
        v.set("id", .str(s.id))
        v.set("type", .str(s.type))
        func opt(_ k: GS, _ p: GS?) {
            if let p { v.set(k, .str(p)) }
        }
        switch s.type {
        case "text":
            v.set("text", .str(s.text ?? ""))
        case "file":
            opt("file", s.file)
            opt("subpath", s.subpath)
        case "link":
            opt("url", s.url)
        case "group":
            opt("label", s.label)
            opt("background", s.background)
            opt("backgroundStyle", s.backgroundStyle)
        default:
            break
        }
        v.set("x", .num(roundJS(x)))
        v.set("y", .num(roundJS(y)))
        v.set("width", .num(roundJS(w)))
        v.set("height", .num(roundJS(h)))
        opt("color", s.color)
        return v
    }

    static func validateNodeSpec(_ s: NodeSpec) throws {
        if !canvasTypes.contains(s.type) {
            throw errf(errInvalidArgs, "type must be text, file, link or group")
        }
        switch s.type {
        case "file":
            if s.file == nil || s.file!.isEmpty { throw errf(errInvalidArgs, "file nodes need file") }
        case "link":
            if s.url == nil || s.url!.isEmpty { throw errf(errInvalidArgs, "link nodes need url") }
        default:
            break
        }
        if let c = s.color, !reCanvasColor.matches(c) {
            throw errf(errInvalidArgs, "color must be 1-6 or #rgb/#rrggbb")
        }
        for f in [s.width, s.height] {
            if let f, f < 1 { throw errf(errInvalidArgs, "width and height must be ≥ 1") }
        }
    }

    static let canvasGap: Double = 40

    /// A position for a new node (SPEC-OPS §7.6 auto-placement).
    fileprivate static func place(_ p: CanvasParse, _ near: GS, _ w: Double, _ h: Double) throws -> (Double, Double) {
        if !near.isEmpty {
            guard let n = p.node(near) else { throw staleCanvas(p, "node \"\(near)\" not found") }
            return (n.x + n.w + canvasGap, n.y)
        }
        if p.nodes.isEmpty { return (0, 0) }
        var minX = Double.infinity, maxY = -Double.infinity
        for n in p.nodes {
            if n.typ == "group" { continue }
            minX = Swift.min(minX, n.x)
            maxY = Swift.max(maxY, n.y + n.h)
        }
        if minX == .infinity { return (0, 0) }
        return (minX, maxY + canvasGap)
    }

    fileprivate static func addNodeTo(_ d: inout CanvasData, _ n: JV, _ group: Bool) {
        if group {
            d.nodes.insert(n, at: 0)
        } else {
            d.nodes.append(n)
        }
    }

    // MARK: - planners

    static func planCanvasNodeAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        var s = try decodeNodeSpec(raw)
        try validateNodeSpec(s)
        let p = try needCanvas(text, ctx)
        if s.id.isEmpty {
            s.id = ctx.nextCanvasID()
        } else if p.ids.contains(s.id) {
            throw errf(errConflict, "node id \"\(s.id)\" exists")
        }
        var w = 250.0, h = 60.0
        if s.type == "file" || s.type == "link" {
            w = 400
            h = 400
        }
        if let v = s.width { w = v }
        if let v = s.height { h = v }
        var x: Double, y: Double
        if let sx = s.x, let sy = s.y {
            x = sx
            y = sy
        } else {
            (x, y) = try place(p, s.near, w, h)
            if let sx = s.x { x = sx }
            if let sy = s.y { y = sy }
        }
        var d = p.data
        addNodeTo(&d, buildNode(s, x, y, w, h), s.type == "group")
        return Plan(edits: commitCanvas(text, p, d),
                    result: .obj(["id": .str(s.id), "x": .num(roundJS(x)), "y": .num(roundJS(y))]))
    }

    fileprivate static let nodeSetKeys: [GS: GS] = [
        "text": "s", "file": "s", "subpath": "s", "url": "s", "label": "s", "background": "s", "backgroundStyle": "s",
        "x": "n", "y": "n", "width": "n", "height": "n", "color": "c",
    ]

    static func planCanvasNodeUpdate(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["id", "set"])
        let id = try a.str("id")
        let set = try a.map("set")
        guard let set, !set.obj.isEmpty else { throw errf(errInvalidArgs, "set is empty") }
        let p = try needCanvas(text, ctx)
        guard let n = p.node(id) else { throw staleCanvas(p, "node \"\(id)\" not found") }
        let keys = set.keys.sorted()
        let out = n.raw.clone()
        for k in keys {
            guard let kind = nodeSetKeys[k] else { throw errf(errInvalidArgs, "key \"\(k)\" cannot be set") }
            let rv = set.get(k)!
            if rv.isNull {
                if kind == "n" || (k == "text" && n.typ == "text") {
                    throw errf(errInvalidArgs, "\(k) cannot be removed")
                }
                out.del(k)
                continue
            }
            switch kind {
            case "n":
                guard rv.isNum else { throw errf(errInvalidArgs, "\(k) must be a number") }
                let f = rv.n
                if (k == "width" || k == "height") && f < 1 { throw errf(errInvalidArgs, "\(k) must be ≥ 1") }
                out.set(k, .num(roundJS(f)))
            default:
                guard rv.isStr else { throw errf(errInvalidArgs, "\(k) must be a string") }
                if kind == "c" && !reCanvasColor.matches(rv.s) {
                    throw errf(errInvalidArgs, "color must be 1-6 or #rgb/#rrggbb")
                }
                out.set(k, .str(rv.s))
            }
        }
        var d = p.data
        for i in d.nodes.indices where d.nodes[i] === n.raw { d.nodes[i] = out }
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["id": .str(id)]))
    }

    fileprivate static func idsArg(_ raw: JV?) throws -> [GS] {
        let a = try OpArgs(raw, ["ids"])
        let ids = try a.strList("ids") ?? []
        if ids.isEmpty { throw errf(errInvalidArgs, "ids is empty") }
        return ids
    }

    static func planCanvasNodeRemove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let ids = try idsArg(raw)
        let p = try needCanvas(text, ctx)
        var rm = Set<GS>()
        for id in ids {
            if p.node(id) == nil { throw staleCanvas(p, "node \"\(id)\" not found") }
            rm.insert(id)
        }
        var d = p.data
        var nodes: [JV] = [], edges: [JV] = []
        for r in d.nodes where !rm.contains(sOr(r.get("id"))) { nodes.append(r) }
        var gone: [GS] = []
        for e in d.edges {
            if e.isObj && (rm.contains(sOr(e.get("fromNode"))) || rm.contains(sOr(e.get("toNode")))) {
                gone.append(sOr(e.get("id")))
                continue
            }
            edges.append(e)
        }
        d.nodes = nodes
        d.edges = edges
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["nodes": .strs(ids), "edges": .strs(gone)]))
    }

    static func autoSides(_ a: CNode, _ b: CNode) -> (GS, GS) {
        let dx = b.x + b.w / 2 - (a.x + a.w / 2)
        let dy = b.y + b.h / 2 - (a.y + a.h / 2)
        if Swift.abs(dx) >= Swift.abs(dy) {
            return dx >= 0 ? ("right", "left") : ("left", "right")
        }
        return dy >= 0 ? ("bottom", "top") : ("top", "bottom")
    }

    static let canvasSides: Set<GS> = ["top", "right", "bottom", "left"]

    static func planCanvasEdgeAdd(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["id", "from", "to", "from_side", "to_side", "to_end", "label", "color"])
        var id = try a.str("id")
        let from = try a.str("from"), to = try a.str("to")
        let fromSide = try a.str("from_side"), toSide = try a.str("to_side"), toEnd = try a.str("to_end")
        let label = try a.optStr("label"), color = try a.optStr("color")
        if (!fromSide.isEmpty && !canvasSides.contains(fromSide)) || (!toSide.isEmpty && !canvasSides.contains(toSide)) {
            throw errf(errInvalidArgs, "sides are top, right, bottom or left")
        }
        if !toEnd.isEmpty && toEnd != "none" && toEnd != "arrow" {
            throw errf(errInvalidArgs, "to_end is none or arrow")
        }
        if let color, !reCanvasColor.matches(color) {
            throw errf(errInvalidArgs, "color must be 1-6 or #rgb/#rrggbb")
        }
        let p = try needCanvas(text, ctx)
        guard let f = p.node(from), let t = p.node(to) else { throw staleCanvas(p, "edge endpoint not found") }
        if id.isEmpty { id = ctx.nextCanvasID() }
        var (fs, ts) = autoSides(f, t)
        if !fromSide.isEmpty { fs = fromSide }
        if !toSide.isEmpty { ts = toSide }
        let e = JV.emptyObj()
        e.set("id", .str(id))
        e.set("fromNode", .str(from))
        e.set("fromSide", .str(fs))
        e.set("toNode", .str(to))
        e.set("toSide", .str(ts))
        if !toEnd.isEmpty { e.set("toEnd", .str(toEnd)) }
        if let color { e.set("color", .str(color)) }
        if let label { e.set("label", .str(label)) }
        var d = p.data
        d.edges.append(e)
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["id": .str(id)]))
    }

    static func planCanvasEdgeRemove(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let ids = try idsArg(raw)
        let p = try needCanvas(text, ctx)
        var have = Set<GS>()
        for e in p.data.edges { have.insert(sOr(e.get("id"))) }
        var rm = Set<GS>()
        for id in ids {
            if !have.contains(id) { throw staleCanvas(p, "edge \"\(id)\" not found") }
            rm.insert(id)
        }
        var d = p.data
        d.edges = d.edges.filter { !rm.contains(sOr($0.get("id"))) }
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["edges": .strs(ids)]))
    }

    static func planCanvasGroup(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["ids", "label", "padding", "id", "color"])
        let ids = try a.strList("ids") ?? []
        let label = try a.optStr("label")
        let padding = try a.optDouble("padding")
        var id = try a.str("id")
        let color = try a.optStr("color")
        if ids.isEmpty { throw errf(errInvalidArgs, "ids is empty") }
        if let color, !reCanvasColor.matches(color) {
            throw errf(errInvalidArgs, "color must be 1-6 or #rgb/#rrggbb")
        }
        let p = try needCanvas(text, ctx)
        var pad = 20.0
        if let padding { pad = Swift.max(0, padding) }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for nid in ids {
            guard let n = p.node(nid) else { throw staleCanvas(p, "node \"\(nid)\" not found") }
            minX = Swift.min(minX, n.x)
            minY = Swift.min(minY, n.y)
            maxX = Swift.max(maxX, n.x + n.w)
            maxY = Swift.max(maxY, n.y + n.h)
        }
        if id.isEmpty { id = ctx.nextCanvasID() }
        let s = NodeSpec(id: id, type: "group", label: label, color: color)
        let g = buildNode(s, minX - pad, minY - pad, maxX - minX + 2 * pad, maxY - minY + 2 * pad)
        var d = p.data
        addNodeTo(&d, g, true)
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["id": .str(id)]))
    }

    static func planCanvasLayout(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        let a = try OpArgs(raw, ["algo", "root", "ids", "gap"])
        let algo = try a.str("algo")
        let root = try a.str("root")
        let ids = try a.strList("ids") ?? []
        let gapArg = try a.optDouble("gap")
        if algo != "grid" && algo != "tree" && algo != "radial" && algo != "timeline" {
            throw errf(errInvalidArgs, "algo is grid, tree, radial or timeline")
        }
        let p = try needCanvas(text, ctx)
        var gap = canvasGap
        if let gapArg { gap = Swift.max(0, gapArg) }
        var targets: [CNode] = []
        if !ids.isEmpty {
            var want = Set<GS>()
            for id in ids {
                if p.node(id) == nil { throw staleCanvas(p, "node \"\(id)\" not found") }
                want.insert(id)
            }
            targets = p.nodes.filter { want.contains($0.id) }
        } else {
            targets = p.nodes.filter { $0.typ != "group" }
        }
        if !root.isEmpty && !targets.contains(where: { $0.id == root }) {
            throw staleCanvas(p, "root \"\(root)\" is not a layout target")
        }
        var pos: [GS: (Double, Double)] = [:]
        if !targets.isEmpty && algo == "timeline" {
            layoutTimeline(gap, targets, &pos)
        } else if !targets.isEmpty {
            layoutNodes(algo, root, gap, targets, p.edges, &pos)
        }
        var d = p.data
        var moved = 0
        for i in d.nodes.indices {
            let r = d.nodes[i]
            let id = sOr(r.get("id"))
            guard let xy = pos[id] else { continue }
            guard let n = p.node(id), n.raw === r else { continue }
            if let xv = r.get("x"), let yv = r.get("y"), xv.isNum, yv.isNum, roundJS(xy.0) == xv.n, roundJS(xy.1) == yv.n {
                continue
            }
            let c = r.clone()
            c.set("x", .num(roundJS(xy.0)))
            c.set("y", .num(roundJS(xy.1)))
            d.nodes[i] = c
            moved += 1
        }
        return Plan(edits: commitCanvas(text, p, d), result: .obj(["moved": .int(moved)]))
    }

    fileprivate static func layoutNodes(_ algo: GS, _ root: GS, _ gap: Double, _ ts: [CNode], _ edges: [JV],
                                        _ pos: inout [GS: (Double, Double)]) {
        var minX = Double.infinity, minY = Double.infinity, maxW = 0.0, maxH = 0.0
        var inSet = Set<GS>()
        for t in ts {
            minX = Swift.min(minX, t.x)
            minY = Swift.min(minY, t.y)
            maxW = Swift.max(maxW, t.w)
            maxH = Swift.max(maxH, t.h)
            inSet.insert(t.id)
        }
        if algo == "grid" {
            let cols = Int(Double(ts.count).squareRoot().rounded(.up))
            for (k, t) in ts.enumerated() {
                pos[t.id] = (minX + Double(k % cols) * (maxW + gap), minY + Double(k / cols) * (maxH + gap))
            }
            return
        }
        var children: [GS: [GS]] = [:]
        var hasIn = Set<GS>()
        for e in edges {
            let f = sOr(e.get("fromNode")), t = sOr(e.get("toNode"))
            if inSet.contains(f) && inSet.contains(t) && f != t {
                children[f, default: []].append(t)
                hasIn.insert(t)
            }
        }
        var roots: [GS] = []
        if !root.isEmpty { roots.append(root) }
        for t in ts where !hasIn.contains(t.id) && t.id != root { roots.append(t.id) }
        var depth: [GS: Int] = [:]
        var levels: [[GS]] = []
        func visit(_ r: GS) {
            if depth[r] != nil { return }
            depth[r] = 0
            var q = [r]
            var qi = 0
            while qi < q.count {
                let c = q[qi]
                qi += 1
                let d = depth[c]!
                while levels.count <= d { levels.append([]) }
                levels[d].append(c)
                for chd in children[c] ?? [] where depth[chd] == nil {
                    depth[chd] = d + 1
                    q.append(chd)
                }
            }
        }
        for r in roots { visit(r) }
        for t in ts { visit(t.id) }
        var byID: [GS: CNode] = [:]
        for t in ts { byID[t.id] = t }
        if algo == "tree" {
            for (d, lv) in levels.enumerated() {
                for (k, id) in lv.enumerated() {
                    pos[id] = (minX + Double(d) * (maxW + 2 * gap), minY + Double(k) * (maxH + gap))
                }
            }
            return
        }
        // radial: the first root stays; rings of radius d·R around its centre.
        let r0 = byID[levels[0][0]]!
        let cx = r0.x + r0.w / 2, cy = r0.y + r0.h / 2
        let R = Swift.max(maxW, maxH) + 2 * gap
        pos[r0.id] = (r0.x, r0.y)
        for (d, lv) in levels.enumerated() {
            let ring = d == 0 ? Array(lv.dropFirst()) : lv
            let m = ring.count
            for (k, id) in ring.enumerated() {
                let n = byID[id]!
                var rad = Double(d) * R
                if d == 0 { rad = R / 2 }
                let ang = 2 * Double.pi * Double(k) / Double(m)
                pos[id] = (cx + rad * cos(ang) - n.w / 2, cy + rad * sin(ang) - n.h / 2)
            }
        }
    }

    // MARK: - read

    fileprivate static func readCanvas(_ p: CanvasParse) -> JV {
        var nodes: [JV] = []
        for n in p.nodes {
            let m = JV.obj(["id": .str(n.id), "type": .str(n.typ), "x": .num(n.x), "y": .num(n.y),
                            "width": .num(n.w), "height": .num(n.h)])
            for k: GS in ["text", "file", "subpath", "url", "label", "color"] {
                if let v = n.raw.get(k), v.isStr { m.set(k, .str(v.s)) }
            }
            nodes.append(m)
        }
        var edges: [JV] = []
        for e in p.edges {
            let m = JV.emptyObj()
            for k: GS in ["id", "fromNode", "fromSide", "toNode", "toSide", "toEnd", "label", "color"] {
                if let v = e.get(k), v.isStr { m.set(k, .str(v.s)) }
            }
            edges.append(m)
        }
        let out = JV.obj(["nodes": .arr(nodes), "edges": .arr(edges)])
        if !p.issues.isEmpty { out.set("issues", .strs(p.issues)) }
        return out
    }

    static func planCanvasRead(_ text: GS, _ raw: JV?, _ ctx: OpCtx) throws -> Plan {
        _ = try OpArgs(raw, [])
        let p = try needCanvas(text, ctx)
        return Plan(result: readCanvas(p))
    }

    /// A new canvas (canvas.create) in the default style.
    static func buildCanvasText(_ nodes: [JV], _ edges: [JV]) -> GS {
        if nodes.isEmpty && edges.isEmpty { return emptyCanvas }
        return serializeCanvas(CanvasData(top: .emptyObj(), nodes: nodes, edges: edges), defaultCanvasStyle)
    }

    // MARK: - canvas.create (multi.go)

    static func planCanvasCreate(_ input: MultiIn, _ raw: JV?, _ ctx: OpCtx) throws -> ([RawStep], JV?) {
        let a = try OpArgs(raw, ["path", "nodes", "edges"])
        let path = try a.str("path")
        var rawNodes: [JV] = []
        if let n = a.raw("nodes"), !n.isNull {
            guard n.isArr else { throw OpArgs.bad("nodes", "[]json.RawMessage") }
            rawNodes = n.arr
        }
        let edgeArgs = try a.objList("edges", ["id", "from", "to", "from_side", "to_side", "label"]) ?? []
        let p = try cleanPath(path, ".canvas")
        if exists(input, p) { throw errf(errConflict, "\(p) exists") }
        var nodes: [JV] = [], edges: [JV] = []
        var byID: [GS: CNode] = [:]
        for (i, rn) in rawNodes.enumerated() {
            var s = try decodeNodeSpec(rn)
            try validateNodeSpec(s)
            if s.id.isEmpty { s.id = ctx.nextCanvasID() }
            if byID[s.id] != nil { throw errf(errInvalidArgs, "duplicate node id \"\(s.id)\"") }
            var w = 250.0, h = 60.0
            if let v = s.width { w = v }
            if let v = s.height { h = v }
            // default layout: a 4-column grid
            var x = Double(i % 4) * (250 + canvasGap), y = Double(i / 4) * (60 + canvasGap) * 2
            if let v = s.x { x = v }
            if let v = s.y { y = v }
            let n = buildNode(s, x, y, w, h)
            byID[s.id] = CNode(id: s.id, typ: s.type, x: roundJS(x), y: roundJS(y), w: roundJS(w), h: roundJS(h), raw: n)
            if s.type == "group" {
                nodes.insert(n, at: 0)
            } else {
                nodes.append(n)
            }
        }
        for e in edgeArgs {
            let eid = try e.str("id"), from = try e.str("from"), to = try e.str("to")
            let fromSide = try e.str("from_side"), toSide = try e.str("to_side"), label = try e.str("label")
            guard let f = byID[from], let t = byID[to] else {
                throw errf(errInvalidArgs, "edge endpoint \"\(from)\"/\"\(to)\" is not a node")
            }
            var id = eid
            if id.isEmpty { id = ctx.nextCanvasID() }
            var (fs, ts) = autoSides(f, t)
            if !fromSide.isEmpty { fs = fromSide }
            if !toSide.isEmpty { ts = toSide }
            if !canvasSides.contains(fs) || !canvasSides.contains(ts) {
                throw errf(errInvalidArgs, "invalid edge side")
            }
            let ev = JV.emptyObj()
            ev.set("id", .str(id))
            ev.set("fromNode", .str(from))
            ev.set("fromSide", .str(fs))
            ev.set("toNode", .str(to))
            ev.set("toSide", .str(ts))
            if !label.isEmpty { ev.set("label", .str(label)) }
            edges.append(ev)
        }
        let st = createStep(p, "canvas", buildCanvasText(nodes, edges), nil, ctx)
        return ([st], .obj(["path": .str(p), "nodes": .int(nodes.count), "edges": .int(edges.count)]))
    }
}
