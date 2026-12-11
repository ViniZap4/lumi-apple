import Foundation
import CoreGraphics
import Observation

/// View model of the canvas view (SPEC-PARTE2 §6) — the logic of
/// web-client `components/canvas/CanvasView.svelte`, UI-free so pointer
/// gestures, keys and commits are unit-testable.
///
/// - The canvas is derived from the text on every change. Invalid JSON
///   (a peer mid-edit in Source) keeps the last good parse on screen,
///   read-only, with a banner.
/// - Gestures move/resize a local *draft*; the text is written once, on
///   drop (no per-frame CRDT traffic). Every write is `Canvas.commit` →
///   one minimal ranged edit; commits over 4 MiB are refused.
@MainActor
@Observable
public final class CanvasBoardModel {
    public enum Editing: Equatable, Sendable {
        case text(id: String, isNew: Bool)
        case label(id: String)
        case edge(id: String)
    }

    public struct Picker: Equatable, Sendable {
        /// What the picker adds: a note, an image file, or a link (the
        /// query is the URL).
        public enum Kind: Sendable, Equatable { case note, image, link }
        public var query: String
        public var at: CGPoint
        public var cursor: Int
        public var kind: Kind = .note

        public init(query: String, at: CGPoint, cursor: Int, kind: Kind = .note) {
            self.query = query; self.at = at; self.cursor = cursor; self.kind = kind
        }
    }

    public enum Gesture: Equatable, Sendable {
        case pan(start: CGPoint, origin: CanvasViewport)
        case move(start: CGPoint, origin: [String: CGRect], moved: Bool)
        case resize(id: String, start: CGPoint, origin: CGRect)
        case connect(from: String, side: CanvasSide, to: CGPoint)
        /// Rubber-band selection (world points); `base` is the selection
        /// it adds to (shift).
        case marquee(start: CGPoint, to: CGPoint, base: [String])
    }

    /// Snap grid (world units) for moves and resizes; Alt disables it.
    public static let grid = 20.0
    /// Smallest node a resize leaves.
    public static let minNodeSize = CGSize(width: 80, height: 40)
    /// Drag on empty space draws a marquee (pan stays on space+drag,
    /// the trackpad and the keys). Off for hosts that still pan there.
    public var emptyDragSelects = false
    /// Image files offered by the "Imagem" picker (hosts that list the
    /// book's attachments set it, or `loadImages`; a typed path works too).
    public var images: [CanvasNoteRef] = []
    /// Lists the book's attachments (book paths) when the image picker
    /// opens.
    @ObservationIgnored public var loadImages: (@MainActor () async -> [String])?
    /// Uploads a file into the book's `attachments/` (name, bytes) and
    /// returns its book path; nil when it failed (the host said why).
    /// Without it the canvas offers no upload and ignores dropped files.
    @ObservationIgnored public var upload: (@MainActor (String, Data) async -> String?)?
    /// Files being uploaded for a drop / the picker (the view shows it).
    public private(set) var uploading = 0

    public enum PreviewState: Equatable, Sendable {
        case loading
        case ok(String)
        case missing
    }

    /// Height of the canvas's own toolbar row.
    public static let toolbarHeight = 44.0
    /// Space the board keeps clear at the top for chrome: the toolbar, or
    /// nothing when the host pane's header carries the title (split
    /// panes: one header row).
    public var topInset = CanvasBoardModel.toolbarHeight
    public static let handleRadius = 7.0

    public private(set) var doc: any LiveText
    public private(set) var text: String
    public private(set) var parse: CanvasParse
    public private(set) var lastGood: (nodes: [CanvasNode], edges: [CanvasEdge]) = ([], [])
    /// The last text that parsed — what "Restaurar última versão válida"
    /// brings back.
    public private(set) var lastValidText: String?
    /// Where the JSON broke (nil when valid, or not a syntax error).
    public private(set) var invalidLocation: CanvasErrorLocation?
    /// The file is two concatenated canvases (two replicas' first writes
    /// into an empty text): "Manter a versão mais recente".
    public private(set) var twoDocuments: (CanvasJSONDocument, CanvasJSONDocument)?
    /// Local geometry during a gesture (never written until drop).
    public private(set) var drafts: [String: CGRect] = [:]
    public private(set) var viewport = CanvasViewport()
    /// The last viewport change should ease (keys, fit), not track a pointer.
    public private(set) var viewportEased = false
    public private(set) var size: CGSize = .zero
    public private(set) var selection: [String] = []
    public private(set) var selectedEdge: String?
    public private(set) var editing: Editing?
    public var draft: String = ""
    public var picker: Picker?
    public private(set) var notice: String?
    public private(set) var pending: String?
    public private(set) var gesture: Gesture?
    public private(set) var hovered: String?
    public var spaceDown = false
    public private(set) var previews: [String: PreviewState] = [:]
    public private(set) var focusRequest = 0
    public private(set) var lastChangeRemote = false

    /// Notes offered by the file-node picker.
    public var notes: [CanvasNoteRef] = []
    @ObservationIgnored public var loadNote: ((String) async -> String?)?
    @ObservationIgnored public var onOpenFile: ((String, Bool) -> Void)?
    @ObservationIgnored public var onOpenURL: ((URL) -> Void)?
    /// Reading asks the host for Edit (a double-click on empty space, the
    /// empty state's button). Nil: the canvas cannot leave Reading.
    @ObservationIgnored public var onRequestEdit: (() -> Void)?
    /// Reading on a canvas the user may edit (the host wired
    /// `onRequestEdit` and the role writes): the empty state offers Edit.
    public var canRequestEdit = false

    @ObservationIgnored private var keys = CanvasKeys()
    @ObservationIgnored private var subscription: LiveTextSubscription?
    @ObservationIgnored private var fitted = false
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var typingTask: Task<Void, Never>?
    @ObservationIgnored var newID: () -> String = { Canvas.newID() }

    public init(doc: any LiveText) {
        self.doc = doc
        let t = doc.read()
        text = t
        parse = Canvas.parse(t)
        adoptParse()
        subscription = doc.subscribe { [weak self] remote in self?.reload(remote: remote) }
    }

    public func rebind(_ newDoc: any LiveText) {
        guard newDoc !== doc else { return }
        subscription?.cancel()
        doc = newDoc
        reload(remote: true)
        subscription = doc.subscribe { [weak self] remote in self?.reload(remote: remote) }
    }

    private func reload(remote: Bool) {
        let t = doc.read()
        lastChangeRemote = remote
        guard t != text else { return }
        text = t
        parse = Canvas.parse(t)
        adoptParse()
    }

    private func adoptParse() {
        if let p = parse.parsed {
            lastGood = (p.nodes, p.edges)
            lastValidText = text
            invalidLocation = nil
            twoDocuments = nil
        } else {
            invalidLocation = CanvasErrorLocation(text: text)
            twoDocuments = CanvasRecover.splitDocuments(text)
        }
        // Drop selection of nodes that are gone.
        let ids = Set(baseNodes.map(\.id))
        if selection.contains(where: { !ids.contains($0) }) { selection = selection.filter(ids.contains) }
        if let e = selectedEdge, !edges.contains(where: { $0.id == e }) { selectedEdge = nil }
        loadPreviews()
        fitIfNeeded()
    }

    // MARK: - Derived

    public var invalid: String? { parse.error }
    /// Reading mode (SPEC-PARTE2 §5a): pan, zoom, select to read, follow
    /// links — never an edit, a move or a delete.
    public var readOnly = false
    public var isEditable: Bool { doc.isEditable && invalid == nil && !readOnly }
    public var issues: [String] { parse.parsed?.issues ?? [] }

    var baseNodes: [CanvasNode] { parse.parsed?.nodes ?? lastGood.nodes }
    public var edges: [CanvasEdge] { parse.parsed?.edges ?? lastGood.edges }

    /// Nodes with in-flight gesture drafts applied (file order = z order).
    public var nodes: [CanvasNode] {
        guard !drafts.isEmpty else { return baseNodes }
        return baseNodes.map { n in
            guard let r = drafts[n.id] else { return n }
            var m = n
            m.rect = r
            return m
        }
    }

    public func node(_ id: String) -> CanvasNode? { nodes.first { $0.id == id } }

    /// The marquee in world coordinates while one is drawn.
    public var marqueeRect: CGRect? {
        guard case let .marquee(a, b, _)? = gesture else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public var selectedNode: CanvasNode? { selection.count == 1 ? node(selection[0]) : nil }
    public var hasSelection: Bool { !selection.isEmpty || selectedEdge != nil }

    // MARK: - Notices / commits

    public func flash(_ msg: String) {
        notice = msg
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// Run lumi-ops/1 canvas ops (SPEC-OPS §7.6, §11): planned in order
    /// against the CURRENT text (each against the text the previous one
    /// left) and applied as ONE `lumi:op` transaction — one undo step.
    @discardableResult
    public func run(_ ops: [OpRequest]) -> Bool {
        guard isEditable else {
            flash(readOnly ? L("board.notice.reading") : (invalid != nil ? L("canvas.notice.invalid_json") : L("board.notice.read_only")))
            return false
        }
        guard !ops.isEmpty else { return false }
        let cur = doc.read()
        let r: OpsLiveResult
        do {
            r = try OpsLive.plan(ops, text: cur, ctx: OpsLive.context(kind: "canvas", frontmatter: doc.opsFrontmatter))
        } catch let e as OpError {
            flash(e.localizedMessage)
            return false
        } catch {
            return false
        }
        guard r.changed else { return false }
        guard r.text.utf8.count <= Canvas.maxBytes else {
            flash(L("canvas.notice.too_large"))
            return false
        }
        doc.applySequential(r.sequential)
        return true
    }

    /// "Linha do tempo" (SPEC-DATES §3.5): `canvas.layout` timeline over
    /// the selection (two or more nodes) or every node — columns by date,
    /// rows by colour; one multi-hunk commit, one undo step.
    @discardableResult
    public func layoutTimeline() -> Bool {
        var args: [(GS, JV)] = [("algo", .str("timeline"))]
        if selection.count > 1 { args.append(("ids", .strs(selection.map { GS($0) }))) }
        let moved = run([OpRequest("canvas.layout", .obj(pairs: args))])
        flash(moved ? L("canvas.notice.timeline") : L("canvas.notice.nothing_to_arrange"))
        return moved
    }

    /// The dates of a text node (chips; SPEC-DATES §1).
    public static func nodeDates(_ text: String) -> Ops.Dates { Ops.nodeDates(GS(text)) }

    /// `canvas.node.update` per patched node (ids sorted, so a batch is
    /// deterministic); geometry is rounded by the planner.
    static func updateOps(_ patches: [String: CanvasPatch]) -> [OpRequest] {
        patches.keys.sorted().compactMap { id in
            guard let p = patches[id], !p.isEmpty else { return nil }
            let set = JV.emptyObj()
            for (k, v) in p { set.set(GS(k), v.map(Self.jv) ?? .null) }
            return OpRequest("canvas.node.update", .obj(["id": .str(id), "set": set]))
        }
    }

    static func jv(_ v: JSONValue) -> JV {
        switch v {
        case .null: return .null
        case let .bool(b): return .bool(b)
        case let .number(n): return .num(n)
        case let .string(s): return .str(s)
        case let .array(a): return .arr(a.map(jv))
        case let .object(o): return .obj(pairs: o.keys.map { (GS($0), jv(o[$0] ?? .null)) })
        }
    }

    /// Legacy whole-model transform (kept for edge patches — label and
    /// colour of an edge have no lumi-ops/1 op): same serializer, one
    /// `lumi:op` transaction.
    @discardableResult
    public func commit(_ op: @escaping CanvasOp) -> Bool {
        guard isEditable else {
            flash(readOnly ? L("board.notice.reading") : (invalid != nil ? L("canvas.notice.invalid_json") : L("board.notice.read_only")))
            return false
        }
        let cur = doc.read()
        let edits = Canvas.commit(cur, op)
        guard Canvas.fitsLimit(cur, edits) else {
            flash(L("canvas.notice.too_large"))
            return false
        }
        if !edits.isEmpty { doc.apply(edits) }
        return !edits.isEmpty
    }

    // MARK: - Invalid JSON recovery

    /// The banner can offer "Restaurar última versão válida".
    public var canRestoreLastValid: Bool {
        invalid != nil && !readOnly && doc.isEditable && lastValidText != nil && lastValidText != doc.read()
    }

    /// Bring back the last text that parsed: minimal per-hunk ranged edits
    /// from the current (broken) text in ONE LiveText apply — a normal
    /// local change, undoable with `u` / ⌘Z like any other.
    @discardableResult
    public func restoreLastValid() -> Bool {
        guard canRestoreLastValid, let good = lastValidText else { return false }
        let cur = doc.read()
        return write(cur, good)
    }

    /// Two concatenated documents: keep the most recent one.
    public var canKeepNewerDocument: Bool {
        invalid != nil && !readOnly && doc.isEditable && twoDocuments != nil
    }

    @discardableResult
    public func keepNewerDocument() -> Bool {
        guard canKeepNewerDocument else { return false }
        let cur = doc.read()
        guard let docs = CanvasRecover.splitDocuments(cur) else { return false }
        let keep = CanvasRecover.newerDocument(docs, lastValid: lastValidText)
        guard write(cur, CanvasRecover.keepDocumentText(cur, keep)) else { return false }
        flash(L("canvas.notice.kept_newest"))
        return true
    }

    /// Minimal per-hunk ranged edits from `cur` to `next`, one transaction.
    private func write(_ cur: String, _ next: String) -> Bool {
        let edits = RangedEdits.diffEdits(cur, next)
        guard !edits.isEmpty else { return false }
        guard Canvas.fitsLimit(cur, edits) else {
            flash(L("canvas.notice.too_large"))
            return false
        }
        doc.apply(edits)
        return true
    }

    // MARK: - Viewport

    public func setSize(_ s: CGSize) {
        guard s != size else { return }
        size = s
        fitIfNeeded()
    }

    private func fitIfNeeded() {
        if !fitted, size.width > 0, size.height > 0, parse.parsed != nil {
            fitted = true
            fitAll(ease: false)
        }
    }

    public func setViewport(_ v: CanvasViewport, ease: Bool = false) {
        viewportEased = ease
        viewportCoasting = false
        viewport = v
    }

    /// The last viewport change is a released pan coasting to rest
    /// (DESIGN-LANGUAGE §6.2.4: exponential friction, τ ≈ 260 ms).
    public private(set) var viewportCoasting = false

    /// Friction time constant of a released pan (s).
    public static let coastTau = 0.26
    /// Below this release speed (pt/s) a pan just stops.
    public static let coastMinSpeed = 120.0
    /// Longest coast (pt), so a flick never throws the board away.
    public static let coastMax = 900.0

    /// Distance a released pan travels: v·τ (the integral of v·e^(−t/τ)),
    /// clamped; zero below the minimum speed.
    public static func coastDistance(velocity: CGVector) -> CGVector {
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed >= coastMinSpeed else { return .zero }
        let d = speed * coastTau
        let k = min(d, coastMax) / d
        return CGVector(dx: velocity.dx * coastTau * k, dy: velocity.dy * coastTau * k)
    }

    public func fitAll(ease: Bool = true) {
        var v = CanvasGeometry.fit(CanvasGeometry.bounds(nodes.map(\.rect)), size.width, size.height - topInset, pad: 56)
        v.y += topInset
        setViewport(v, ease: ease)
    }

    public func zoom(by factor: Double, at p: CGPoint? = nil, ease: Bool = true) {
        let c = p ?? CGPoint(x: size.width / 2, y: size.height / 2)
        setViewport(CanvasGeometry.zoomAt(viewport, c.x, c.y, factor), ease: ease)
    }

    public func pan(dx: Double, dy: Double, ease: Bool = false) {
        setViewport(CanvasGeometry.panBy(viewport, dx, dy), ease: ease)
    }

    /// Scroll offset (world units) of node content taller than its box.
    public private(set) var nodeScroll: [String: Double] = [:]
    /// How much each node's content overflows its box (world units),
    /// measured by the view.
    @ObservationIgnored public var nodeOverflow: [String: Double] = [:]

    /// Wheel / trackpad: over a selected node whose content overflows,
    /// the content scrolls inside the node (#11, #19); else the board
    /// pans (⌘ / pinch zooms).
    public func wheel(_ e: CanvasGeometry.Wheel, at p: CGPoint) {
        if !(e.ctrl || e.meta), case let .node(id) = hitTest(p), selection.contains(id),
           let over = nodeOverflow[id], over > 0.5 {
            let unit: Double = e.deltaMode == 1 ? 16 : e.deltaMode == 2 ? 400 : 1
            let cur = nodeScroll[id] ?? 0
            let next = max(0, min(over, cur + e.deltaY * unit / max(0.05, viewport.zoom)))
            if next != cur { nodeScroll[id] = next }
            return
        }
        setViewport(CanvasGeometry.wheel(viewport, e, at: p))
    }

    public func world(_ screen: CGPoint) -> CGPoint { CanvasGeometry.toWorld(viewport, screen) }

    public var centerWorld: CGPoint { world(CGPoint(x: size.width / 2, y: size.height / 2)) }

    /// Pan so `n` is visible.
    public func reveal(_ n: CanvasNode) {
        let r = CanvasGeometry.toScreen(viewport, n.rect)
        let pad = 40.0
        guard size.width > 0 else { return }
        if r.minX >= pad, r.minY >= topInset + pad, r.maxX <= size.width - pad, r.maxY <= size.height - pad { return }
        let c = CanvasGeometry.toScreen(viewport, CGPoint(x: n.rect.midX, y: n.rect.midY))
        pan(dx: size.width / 2 - c.x, dy: (size.height + topInset) / 2 - c.y, ease: true)
    }

    // MARK: - Selection / editing

    public func select(_ ids: [String], edge: String? = nil) {
        selection = ids
        selectedEdge = edge
    }

    public func startEdit(_ n: CanvasNode, isNew: Bool = false) {
        guard isEditable else { return flash(readOnly ? L("board.notice.reading") : L("board.notice.read_only")) }
        select([n.id])
        switch n.type {
        case .text:
            editing = .text(id: n.id, isNew: isNew)
            draft = n.text
        case .group:
            editing = .label(id: n.id)
            draft = n.label ?? ""
        default: break
        }
    }

    public func startEdgeEdit(_ e: CanvasEdge) {
        guard isEditable else { return flash(readOnly ? L("board.notice.reading") : L("board.notice.read_only")) }
        select([], edge: e.id)
        editing = .edge(id: e.id)
        draft = e.label ?? ""
    }

    /// Typing in a node edits the draft only: Esc / click-out commits
    /// the whole edit as ONE transaction, one undo step (batch 1202).
    public func draftChanged() {}

    public func flushTyping() {
        typingTask?.cancel()
        typingTask = nil
        if case let .text(id, _) = editing {
            let t = draft
            run(Self.updateOps([id: [("text", .string(t))]]))
        }
    }

    public func finishEdit() {
        guard let e = editing else { return }
        typingTask?.cancel()
        typingTask = nil
        editing = nil
        let t = draft
        let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
        switch e {
        case let .text(id, isNew):
            if isNew && trimmed.isEmpty { run([OpRequest("canvas.node.remove", .obj(["ids": .strs([GS(id)])]))]) }
            else { run(Self.updateOps([id: [("text", .string(t))]])) }
        case let .label(id):
            run(Self.updateOps([id: [("label", trimmed.isEmpty ? nil : .string(trimmed))]]))
        case let .edge(id):
            commit(Canvas.patchEdge(id, [("label", trimmed.isEmpty ? nil : .string(trimmed))]))
        }
        focusRequest += 1
    }

    // MARK: - Creating

    public func addText(at p: CGPoint) {
        guard isEditable else { return flash(readOnly ? L("board.notice.reading") : (invalid != nil ? L("canvas.notice.invalid_json") : L("board.notice.read_only"))) }
        let id = newID()
        let add = OpRequest("canvas.node.add", .obj([
            "id": .str(id), "type": .str("text"), "text": .str(""), "x": .num(JSNumber.round(p.x - 125)), "y": .num(JSNumber.round(p.y - 30)),
            "width": .int(250), "height": .int(60),
        ]))
        if run([add]) {
            select([id])
            editing = .text(id: id, isNew: true)
            draft = ""
        }
    }

    func nextSlot(_ w: Double) -> CGPoint {
        if let s = selectedNode { return CGPoint(x: s.x + s.width + 60 + w / 2, y: s.y + 30) }
        return centerWorld
    }

    public static func isImagePath(_ p: String) -> Bool { imageExt.contains((p as NSString).pathExtension.lowercased()) }

    /// Video, audio and PDF attachments: shown as a file card, never
    /// previewed as a note.
    public static func isMediaPath(_ p: String) -> Bool { mediaExt.contains((p as NSString).pathExtension.lowercased()) }

    /// Add file nodes for book `paths` at world point `at` (the first
    /// centred there, the next ones cascading) as ONE transaction — one
    /// undo step — and select them.
    @discardableResult
    public func addFiles(_ paths: [String], at: CGPoint) -> Bool {
        guard !paths.isEmpty else { return false }
        var ids: [String] = []
        var ops: [OpRequest] = []
        for (i, path) in paths.enumerated() {
            let id = newID()
            ids.append(id)
            let media = Self.isMediaPath(path) && !Self.isImagePath(path)
            let (w, h) = media ? (320, 120) : (400, 300)
            let d = Double(i) * 40
            ops.append(OpRequest("canvas.node.add", .obj([
                "id": .str(id), "type": .str("file"), "file": .str(GS(path)),
                "x": .num(JSNumber.round(at.x - Double(w) / 2 + d)), "y": .num(JSNumber.round(at.y - Double(h) / 2 + d)),
                "width": .int(w), "height": .int(h),
            ])))
        }
        guard run(ops) else { return false }
        select(ids)
        focusRequest += 1
        return true
    }

    /// Upload `files` (name, bytes) into the book and add a file node per
    /// upload that landed at world point `at`, in one transaction (a drop
    /// on the canvas, or "Enviar arquivo…" in the image picker).
    public func uploadAndAdd(_ files: [(name: String, data: Data)], at: CGPoint) async {
        guard isEditable, let upload, !files.isEmpty else {
            if !isEditable { flash(readOnly ? L("board.notice.reading") : L("board.notice.read_only")) }
            return
        }
        picker = nil
        uploading += files.count
        var paths: [String] = []
        for f in files {
            if let p = await upload(f.name, f.data) { paths.append(p) }
            uploading -= 1
        }
        addFiles(paths, at: at)
    }

    /// Files a drop may add: the attachment types the server accepts.
    public static func droppable(_ name: String) -> Bool { AttachmentKind.isAllowed(name) }

    public var pickList: [CanvasNoteRef] {
        guard let picker, picker.kind != .link else { return [] }
        let q = picker.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = picker.kind == .image ? images : notes
        return Array(pool.filter { q.isEmpty || $0.path.lowercased().contains(q) || ($0.title ?? "").lowercased().contains(q) }.prefix(50))
    }

    public func openPicker(at: CGPoint? = nil, kind: Picker.Kind = .note) {
        guard isEditable else { return flash(readOnly ? L("board.notice.reading") : L("board.notice.read_only")) }
        if editing != nil { finishEdit() }
        picker = Picker(query: "", at: at ?? nextSlot(400), cursor: 0, kind: kind)
        if kind == .image, let loadImages {
            Task { [weak self] in
                let list = await loadImages()
                self?.images = list.filter(Self.isImagePath).sorted().map { CanvasNoteRef(path: $0, title: ($0 as NSString).lastPathComponent) }
            }
        }
    }

    public func pick(_ n: CanvasNoteRef) {
        let at = picker?.at ?? centerWorld
        picker = nil
        let id = newID()
        let add = OpRequest("canvas.node.add", .obj([
            "id": .str(id), "type": .str("file"), "file": .str(GS(n.path)), "x": .num(JSNumber.round(at.x - 200)),
            "y": .num(JSNumber.round(at.y - 150)), "width": .int(400), "height": .int(300),
        ]))
        if run([add]) {
            select([id])
        }
        focusRequest += 1
    }

    /// Enter in a picker with no list match: a typed image path or URL.
    func pickTyped() -> Bool {
        guard let p = picker else { return false }
        let q = p.query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch p.kind {
        case .link:
            guard Self.safeURL(q) != nil else {
                flash(L("canvas.notice.paste_link"))
                return true
            }
            picker = nil
            let id = newID()
            let add = OpRequest("canvas.node.add", .obj([
                "id": .str(id), "type": .str("link"), "url": .str(GS(q)), "x": .num(JSNumber.round(p.at.x - 200)),
                "y": .num(JSNumber.round(p.at.y - 120)), "width": .int(400), "height": .int(240),
            ]))
            if run([add]) { select([id]) }
            focusRequest += 1
            return true
        case .image:
            guard Self.isImagePath(q) else { return false }
            pick(CanvasNoteRef(path: NoteTree.normalizePath(q)))
            return true
        case .note:
            return false
        }
    }

    /// The floating toolbar: what to add at the viewport centre.
    public enum AddKind: Sendable { case text, note, link, group, image }

    public func add(_ kind: AddKind) {
        let c = centerWorld
        switch kind {
        case .text: addText(at: c)
        case .note: openPicker(at: c)
        case .image: openPicker(at: c, kind: .image)
        case .link: openPicker(at: c, kind: .link)
        case .group:
            guard isEditable else { return flash(readOnly ? L("board.notice.reading") : L("board.notice.read_only")) }
            let id = newID()
            let add = OpRequest("canvas.node.add", .obj([
                "id": .str(id), "type": .str("group"), "label": .str("Grupo"), "x": .num(JSNumber.round(c.x - 240)),
                "y": .num(JSNumber.round(c.y - 160)), "width": .int(480), "height": .int(320),
            ]))
            if run([add]), let n = node(id) { startEdit(n) }
        }
    }

    /// Picker keys (the query field owns the keyboard).
    public func pickerKey(_ e: StructuredKey) -> Bool {
        guard var p = picker else { return false }
        switch (e.key, e.ctrl) {
        case ("Escape", _):
            picker = nil
            focusRequest += 1
        case ("ArrowDown", _), ("n", true):
            p.cursor = min(max(0, pickList.count - 1), p.cursor + 1)
            picker = p
        case ("ArrowUp", _), ("p", true):
            p.cursor = max(0, p.cursor - 1)
            picker = p
        case ("Enter", _):
            let list = pickList
            if pickTyped() { break }
            if list.indices.contains(p.cursor) { pick(list[p.cursor]) }
        default:
            return false
        }
        return true
    }

    // MARK: - Opening

    public static func safeURL(_ u: String) -> URL? {
        guard let url = URL(string: u), let s = url.scheme?.lowercased(), s == "http" || s == "https", url.host != nil else { return nil }
        return url
    }

    public func open(_ n: CanvasNode, split: Bool = false) {
        switch n.type {
        case .file:
            // An attachment is not a note: the node shows it.
            if Self.isImagePath(n.file) || Self.isMediaPath(n.file) { return flash(L("canvas.notice.attachment")) }
            // `subpath` (`#Título`, `#^id`): opening goes to it.
            if !n.file.isEmpty { onOpenFile?(n.file + (n.subpath.map { $0.hasPrefix("#") ? $0 : "#" + $0 } ?? ""), split) }
        case .link:
            guard let u = Self.safeURL(n.url) else { return flash(L("canvas.notice.only_http")) }
            onOpenURL?(u)
        default: break
        }
    }

    public func activate() {
        if let id = selectedEdge, let e = edges.first(where: { $0.id == id }) {
            startEdgeEdit(e)
            return
        }
        guard let n = selectedNode else { return }
        if n.type == .text || n.type == .group { startEdit(n) } else { open(n) }
    }

    public func setColor(_ c: String?) {
        let v: JSONValue? = c.map { .string($0) }
        if let e = selectedEdge { commit(Canvas.patchEdge(e, [("color", v)])) }
        else if !selection.isEmpty {
            var patches: [String: CanvasPatch] = [:]
            for id in selection { patches[id] = [("color", v)] }
            run(Self.updateOps(patches))
        }
    }

    public func deleteSelection() {
        guard hasSelection else { return }
        // `canvas.node.remove` also drops every edge touching the nodes;
        // a selected edge goes with `canvas.edge.remove` when it survives.
        var ops: [OpRequest] = []
        if !selection.isEmpty { ops.append(OpRequest("canvas.node.remove", .obj(["ids": .strs(selection.map { GS($0) })]))) }
        if let e = selectedEdge {
            let touching = edges.first { $0.id == e }.map { selection.contains($0.fromNode) || selection.contains($0.toNode) } ?? false
            if !touching { ops.append(OpRequest("canvas.edge.remove", .obj(["ids": .strs([GS(e)])]))) }
        }
        if run(ops) { select([]) }
    }

    // MARK: - File previews

    private static let imageExt: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "avif", "bmp"]
    private static let mediaExt: Set<String> = ["mp4", "webm", "mov", "mp3", "m4a", "ogg", "wav", "pdf"]

    /// Key of a file node's preview: the file plus its `subpath`.
    public static func previewKey(_ n: CanvasNode) -> String {
        n.file + (n.subpath.map { $0.hasPrefix("#") ? $0 : "#" + $0 } ?? "")
    }

    private func loadPreviews() {
        for n in baseNodes where n.type == .file {
            let f = n.file
            let key = Self.previewKey(n)
            let ext = (f as NSString).pathExtension.lowercased()
            guard !f.isEmpty, previews[key] == nil, !Self.imageExt.contains(ext), !Self.mediaExt.contains(ext), ext != "canvas" else { continue }
            guard let loadNote else {
                previews[key] = .missing
                continue
            }
            previews[key] = .loading
            let subpath = n.subpath.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            Task { [weak self] in
                let md = await loadNote(f)
                // A `subpath` shows that section / block (LFM 1.2 §3.16).
                let shown = md.flatMap { subpath?.isEmpty == false ? Transclusion.fragment($0, subpath: subpath) : $0 }
                let preview: PreviewState = shown.map { .ok($0.components(separatedBy: "\n").prefix(40).joined(separator: "\n")) } ?? .missing
                self?.previews[key] = preview
            }
        }
    }

    /// Preview state of a file node (set by tests / hosts that preload).
    public func setPreview(_ path: String, _ state: PreviewState) { previews[path] = state }

    /// Call after setting `loadNote` to fetch previews for existing nodes.
    public func refreshPreviews() {
        previews = previews.filter { $0.value != .missing }
        loadPreviews()
    }

    // MARK: - Pointer gestures (screen coordinates of the canvas view)

    public enum Hit: Equatable, Sendable {
        case handle(id: String, side: CanvasSide)
        case resize(id: String)
        case node(id: String)
        case edge(id: String)
        case empty
    }

    /// What is under screen point `p`.
    public func hitTest(_ p: CGPoint) -> Hit {
        let w = world(p)
        if isEditable {
            // Side handles of the selected / hovered node, then its resize corner.
            for id in [selectedNode?.id, hovered].compactMap({ $0 }) {
                guard let n = node(id) else { continue }
                for side in CanvasSide.allCases {
                    let s = CanvasGeometry.toScreen(viewport, CanvasGeometry.sidePoint(n.rect, side))
                    if hypot(s.x - p.x, s.y - p.y) <= Self.handleRadius + 3 { return .handle(id: id, side: side) }
                }
            }
            if let n = selectedNode {
                let r = CanvasGeometry.toScreen(viewport, n.rect)
                if p.x >= r.maxX - 14, p.x <= r.maxX + 4, p.y >= r.maxY - 14, p.y <= r.maxY + 4 { return .resize(id: n.id) }
            }
        }
        let byId = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let n = CanvasGeometry.hitNode(nodes, w), n.type != .group { return .node(id: n.id) }
        for e in edges.reversed() {
            guard let a = byId[e.fromNode], let b = byId[e.toNode] else { continue }
            let g = CanvasGeometry.edgeGeometry(e, a.rect, b.rect)
            if CanvasGeometry.distance(w, to: g) * viewport.zoom <= 6 { return .edge(id: e.id) }
        }
        if let n = CanvasGeometry.hitNode(nodes, w) { return .node(id: n.id) }
        return .empty
    }

    public func hover(_ p: CGPoint?) {
        guard gesture == nil else { return }
        let id: String?
        if let p, case let .node(nid) = hitTest(p) { id = nid } else if let p, case let .handle(hid, _) = hitTest(p) { id = hid } else { id = nil }
        if id != hovered { hovered = id }
    }

    public func pointerDown(at p: CGPoint, shift: Bool = false, panning: Bool = false) {
        focusRequest += 1
        if picker != nil { picker = nil }
        if editing != nil { finishEdit() }
        if panning || spaceDown {
            gesture = .pan(start: p, origin: viewport)
            return
        }
        let w = world(p)
        switch hitTest(p) {
        case let .handle(id, side):
            gesture = .connect(from: id, side: side, to: w)
        case let .resize(id):
            guard let n = node(id) else { return }
            select([id])
            gesture = .resize(id: id, start: w, origin: n.rect)
        case let .node(id):
            if shift { select(selection.contains(id) ? selection.filter { $0 != id } : selection + [id]) }
            else if !selection.contains(id) { select([id]) }
            guard isEditable else { return }
            // Moving a group carries the nodes inside it.
            var ids = Set(selection.contains(id) ? selection : [id])
            let all = nodes
            for g in all where ids.contains(g.id) && g.type == .group {
                for n in all where n.id != g.id && CanvasGeometry.contains(g.rect, n.rect) { ids.insert(n.id) }
            }
            var origin: [String: CGRect] = [:]
            for n in all where ids.contains(n.id) { origin[n.id] = n.rect }
            gesture = .move(start: w, origin: origin, moved: false)
        case let .edge(id):
            select([], edge: id)
        case .empty:
            if !shift { select([]) }
            if emptyDragSelects && isEditable || emptyDragSelects && shift {
                gesture = .marquee(start: w, to: w, base: shift ? selection : [])
            } else {
                gesture = .pan(start: p, origin: viewport)
            }
        }
    }

    static func snap(_ v: Double) -> Double { (v / grid).rounded() * grid }

    /// `snap`: moves and resizes land on the 20-unit grid (the view
    /// passes false while Alt is held).
    public func pointerMove(to p: CGPoint, snap: Bool = false) {
        guard let g = gesture else { return }
        switch g {
        case let .pan(start, origin):
            setViewport(CanvasViewport(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y, zoom: origin.zoom))
        case let .move(start, origin, moved):
            let w = world(p)
            let dx = w.x - start.x, dy = w.y - start.y
            if !moved && hypot(dx, dy) * viewport.zoom < 3 { return }
            gesture = .move(start: start, origin: origin, moved: true)
            var mdx = dx, mdy = dy
            if snap, let bx = origin.values.map(\.minX).min(), let by = origin.values.map(\.minY).min() {
                // The moved block's top-left lands on the grid; every
                // node keeps its offset inside the block.
                mdx = Self.snap(bx + dx) - bx
                mdy = Self.snap(by + dy) - by
            }
            var next: [String: CGRect] = [:]
            for (id, o) in origin { next[id] = CGRect(x: JSNumber.round(o.minX + mdx), y: JSNumber.round(o.minY + mdy), width: o.width, height: o.height) }
            drafts = next
        case let .resize(id, start, origin):
            let w = world(p)
            var wd = origin.width + w.x - start.x, ht = origin.height + w.y - start.y
            if snap {
                wd = Self.snap(origin.minX + wd) - origin.minX
                ht = Self.snap(origin.minY + ht) - origin.minY
            }
            drafts = [id: CGRect(x: origin.minX, y: origin.minY,
                                 width: max(Self.minNodeSize.width, JSNumber.round(wd)),
                                 height: max(Self.minNodeSize.height, JSNumber.round(ht)))]
        case let .marquee(start, _, base):
            let to = world(p)
            gesture = .marquee(start: start, to: to, base: base)
            let r = CGRect(x: min(start.x, to.x), y: min(start.y, to.y), width: abs(start.x - to.x), height: abs(start.y - to.y))
            // Nodes the band touches (groups only when wholly inside).
            let hit = nodes.filter { $0.type == .group ? r.contains($0.rect) : r.intersects($0.rect) }.map(\.id)
            let next = base + hit.filter { !base.contains($0) }
            if next != selection { select(next) }
        case let .connect(from, side, _):
            gesture = .connect(from: from, side: side, to: world(p))
        }
    }

    /// `velocity` (pt/s) and `inertia` (motion allowed): a released pan
    /// coasts on; under reduced motion it stops where it was let go.
    public func pointerUp(velocity: CGVector = .zero, inertia: Bool = false) {
        guard let g = gesture else { return }
        gesture = nil
        if case .pan = g, inertia {
            let d = Self.coastDistance(velocity: velocity)
            if d != .zero {
                setViewport(CanvasGeometry.panBy(viewport, d.dx, d.dy), ease: true)
                viewportCoasting = true
            }
            return
        }
        let d = drafts
        switch g {
        case let .move(_, _, moved):
            drafts = [:]
            if moved {
                var patches: [String: CanvasPatch] = [:]
                for (id, r) in d { patches[id] = [("x", .number(r.minX)), ("y", .number(r.minY))] }
                run(Self.updateOps(patches))
            }
        case .resize:
            drafts = [:]
            var patches: [String: CanvasPatch] = [:]
            for (id, r) in d { patches[id] = [("width", .number(r.width)), ("height", .number(r.height))] }
            run(Self.updateOps(patches))
        case let .connect(from, side, to):
            if let target = CanvasGeometry.hitNode(nodes.filter { $0.id != from }, to) {
                let id = newID()
                let args = JV.obj(["id": .str(id), "from": .str(from), "to": .str(target.id), "from_side": .str(side.rawValue),
                                   "to_side": .str(CanvasGeometry.nearestSide(target.rect, to).rawValue)])
                if run([OpRequest("canvas.edge.add", args)]) {
                    select([], edge: id)
                }
            } else if let src = node(from), hypot(to.x - CanvasGeometry.sidePoint(src.rect, side).x,
                                                  to.y - CanvasGeometry.sidePoint(src.rect, side).y) * viewport.zoom >= 40 {
                connectToEmpty(from: from, side: side, at: to)
            }
        case .pan, .marquee:
            break
        }
    }

    /// A side handle dropped on empty space: a new text node there, joined
    /// by an edge — both in ONE transaction — and the node opens for
    /// typing.
    func connectToEmpty(from: String, side: CanvasSide, at to: CGPoint) {
        let w = 250.0, h = 60.0
        let toSide: CanvasSide
        let origin: CGPoint
        switch side {
        case .right: toSide = .left; origin = CGPoint(x: to.x, y: to.y - h / 2)
        case .left: toSide = .right; origin = CGPoint(x: to.x - w, y: to.y - h / 2)
        case .bottom: toSide = .top; origin = CGPoint(x: to.x - w / 2, y: to.y)
        case .top: toSide = .bottom; origin = CGPoint(x: to.x - w / 2, y: to.y - h)
        }
        let nid = newID(), eid = newID()
        let add = OpRequest("canvas.node.add", .obj([
            "id": .str(GS(nid)), "type": .str("text"), "text": .str(""), "x": .num(JSNumber.round(origin.x)),
            "y": .num(JSNumber.round(origin.y)), "width": .num(w), "height": .num(h),
        ]))
        let edge = OpRequest("canvas.edge.add", .obj(["id": .str(GS(eid)), "from": .str(GS(from)), "to": .str(GS(nid)),
                                                       "from_side": .str(GS(side.rawValue)), "to_side": .str(GS(toSide.rawValue))]))
        if run([add, edge]) {
            select([nid])
            editing = .text(id: nid, isNew: true)
            draft = ""
        }
    }

    public func pinch(_ factor: Double, at p: CGPoint, origin: CanvasViewport) {
        setViewport(CanvasGeometry.zoomAt(origin, p.x, p.y, factor))
    }

    public func doubleClick(at p: CGPoint, command: Bool = false) {
        switch hitTest(p) {
        case let .node(id), let .handle(id, _), let .resize(id):
            guard let n = node(id) else { return }
            switch n.type {
            case .text: startEdit(n)
            case .group:
                // The label strip edits the label; inside the frame adds a node.
                let r = CanvasGeometry.toScreen(viewport, n.rect)
                if p.y < r.minY + 28 { startEdit(n) } else { addText(at: world(p)) }
            default: open(n, split: command)
            }
        case let .edge(id):
            if let e = edges.first(where: { $0.id == id }) { startEdgeEdit(e) }
        case .empty:
            // Reading: the gesture that creates in Edit is the way in.
            if readOnly {
                if canRequestEdit, let onRequestEdit { onRequestEdit() } else { flash(L("board.notice.read_only")) }
                return
            }
            addText(at: world(p))
        }
    }

    /// What the canvas says when it has no node (nil: it has nodes, or
    /// the JSON is invalid and its banner speaks). pt-BR, as the UI.
    public var emptyState: CanvasEmptyState? {
        guard nodes.isEmpty, invalid == nil else { return nil }
        if readOnly { return canRequestEdit ? .readingWritable : .readOnly }
        return isEditable ? .editing : .readOnly
    }

    // MARK: - Keyboard

    /// True when the host's shell router feeds every key to `handleKey`;
    /// the view's own `.onKeyPress` then stays out (no double handling).
    public var hostRoutesKeys = false

    @discardableResult
    public func handleViewKey(_ e: StructuredKey) -> Bool {
        if hostRoutesKeys { return false }
        return handleKey(e)
    }

    @discardableResult
    public func handleKey(_ e: StructuredKey) -> Bool {
        if picker != nil { return pickerKey(e) }
        if editing != nil { return false }
        let had = keys.pending
        let action = keys.feed(e, hasSelection: hasSelection)
        pending = keys.pending
        guard let action else { return keys.pending != nil || had != nil }
        switch action {
        case let .cycle(dir):
            let order = CanvasGeometry.readingOrder(nodes)
            guard !order.isEmpty else { break }
            let i = selectedNode.flatMap { s in order.firstIndex { $0.id == s.id } }
            let next = i.map { ($0 + dir + order.count) % order.count } ?? (dir > 0 ? 0 : order.count - 1)
            select([order[next].id])
            reveal(order[next])
        case .activate: activate()
        case let .openFile(split):
            if let n = selectedNode, n.type == .file { open(n, split: split) }
        case let .pan(dx, dy): pan(dx: dx, dy: dy, ease: true)
        case let .nudge(dx, dy):
            var patches: [String: CanvasPatch] = [:]
            for id in selection {
                guard let n = node(id) else { continue }
                patches[id] = [("x", .number(n.x + dx)), ("y", .number(n.y + dy))]
            }
            if !patches.isEmpty { run(Self.updateOps(patches)) }
        case let .zoom(factor): zoom(by: factor)
        case .fit: fitAll()
        case .addText: addText(at: nextSlot(250))
        case .addFile: openPicker()
        case .delete: deleteSelection()
        case let .color(c): setColor(c)
        case .undo: if isEditable { doc.undo() }
        case .redo: if isEditable { doc.redo() }
        case .escape:
            if hasSelection { select([]) } else { return false }
        }
        return true
    }
}

/// The empty canvas's message (SPEC-PARTE2 §6): calm, centred, and the
/// way to start (web `CanvasView.svelte` `.cv-empty`, same copy).
public enum CanvasEmptyState: Sendable, Equatable {
    /// Reading, the user may edit: `e` or a double-click to edit, and an
    /// Editar button.
    case readingWritable
    /// Edit: how to create a card.
    case editing
    /// Nothing can change (Viewer, mirror, loading): the title only.
    case readOnly

    public static var title: String { L("canvas.empty.title") }
    /// The hint line as (text, isKey) runs; nil for `.readOnly`.
    public var hint: [(String, Bool)]? {
        switch self {
        case .readingWritable: return [(L("canvas.empty.press"), false), ("e", true), (L("canvas.empty.to_edit"), false)]
        case .editing: return [("at", true), (L("canvas.empty.creates_card"), false), ("af", true), (L("canvas.empty.adds_note"), false)]
        case .readOnly: return nil
        }
    }
}

// MARK: - Timeline axis (view only)

/// One column of a canvas that reads as a timeline: the dated text
/// nodes of one primary date, all at one x.
public struct CanvasTimelineColumn: Equatable, Sendable {
    public var date: String
    public var x: Double
    public var width: Double
}

extension CanvasBoardModel {
    /// The date columns of a canvas laid out as a timeline (SPEC-DATES
    /// §3.5), or nil when it does not read as one: at least two distinct
    /// primary dates among text nodes, every node of a date at one x, and
    /// x growing with the date. `top` is the dated nodes' smallest y.
    public static func timelineColumns(_ nodes: [CanvasNode]) -> (columns: [CanvasTimelineColumn], top: Double)? {
        var byDate: [String: (x: Double, w: Double)] = [:]
        var top = Double.infinity
        for n in nodes where n.type == .text {
            let d = nodeDates(n.text).primary.str
            guard !d.isEmpty else { continue }
            if let c = byDate[d] {
                guard abs(c.x - n.x) < 0.5 else { return nil }
                byDate[d] = (c.x, max(c.w, n.width))
            } else {
                byDate[d] = (n.x, n.width)
            }
            top = min(top, n.y)
        }
        guard byDate.count >= 2 else { return nil }
        let cols = byDate.map { CanvasTimelineColumn(date: $0.key, x: $0.value.x, width: $0.value.w) }.sorted { $0.date < $1.date }
        for i in 1..<cols.count where cols[i].x <= cols[i - 1].x { return nil }
        return (cols, top)
    }
}
