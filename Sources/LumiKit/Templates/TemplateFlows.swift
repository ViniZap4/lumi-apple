import Foundation

// Templates, folder rules and task → note on the Mac (docs/SPEC-TEMPLATES.md
// §6.2): the pure pieces the app's flows use. The ops themselves
// (note.create with template/kind/rules, template.list, template.insert,
// task.promote, card.promote) are the shared planners, called by registry
// name: local books plan them here over the book's files (inline
// frontmatter, whole files), server books send them to the executor.

// MARK: - Wire shapes

/// One `template.list` row (§4.4).
public struct TemplateEntry: Identifiable, Equatable, Hashable, Sendable {
    /// Book path (`Modelos/Projeto.md`).
    public var path: String
    /// Relative to the templates folder, without extension (`Sub/Ata`).
    public var name: String
    /// markdown | board | canvas
    public var kind: String
    /// Body without frontmatter, at most 8 lines, placeholders raw.
    public var preview: String?

    public var id: String { path }

    public init(path: String, name: String, kind: String = "markdown", preview: String? = nil) {
        self.path = path
        self.name = name
        self.kind = kind
        self.preview = preview
    }

    public static func from(_ v: JV) -> TemplateEntry? {
        guard v.isObj, let p = v["path"], p.isStr, !p.s.isEmpty else { return nil }
        let kind = v["kind"]?.strOr("").str ?? ""
        let preview = v["preview"].flatMap { $0.isStr ? $0.s.str : nil }
        return TemplateEntry(path: p.s.str, name: v["name"]?.strOr("").str ?? "", kind: kind.isEmpty ? "markdown" : kind,
                             preview: preview)
    }
}

/// A `template.list` result.
public struct TemplateList: Equatable, Sendable {
    public var folder: String
    public var templates: [TemplateEntry]
    public var truncated: Bool

    public init(folder: String = TemplatesConfig.defaultFolder.str, templates: [TemplateEntry] = [], truncated: Bool = false) {
        self.folder = folder
        self.templates = templates
        self.truncated = truncated
    }

    public static func from(result v: JV?) -> TemplateList {
        let folder = v?["folder"]?.strOr("").str ?? ""
        return TemplateList(folder: folder.isEmpty ? TemplatesConfig.defaultFolder.str : folder,
                            templates: (v?["templates"]?.arr ?? []).compactMap(TemplateEntry.from),
                            truncated: v?["truncated"]?.b ?? false)
    }

    /// The rows a picker shows: insertion and promotions take markdown
    /// templates only.
    public func shown(markdownOnly: Bool, filter: String) -> [TemplateEntry] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return templates.filter { t in
            (!markdownOnly || t.kind == "markdown")
                && (q.isEmpty || t.name.lowercased().contains(q) || (t.preview ?? "").lowercased().contains(q))
        }
    }
}

/// What a create (note.create, task.promote, card.promote) reports: for
/// the toast, opening the note and placing the caret.
public struct TemplateCreated: Equatable, Sendable {
    /// The new note's book path.
    public var path: String
    /// Its server id (executor steps), when known.
    public var noteID: String?
    /// Non-markdown kind (`board`, `canvas`).
    public var kind: String?
    /// The template that filled it.
    public var template: String?
    /// The caret after creation (UTF-16 in the new note's text).
    public var cursor: Int?
    /// The rule's folder when a folder rule named, filled or shaped it.
    public var rule: String?
    /// task.promote / card.promote: the link that replaced the item.
    public var link: String?

    public init(path: String, noteID: String? = nil, kind: String? = nil, template: String? = nil, cursor: Int? = nil,
                rule: String? = nil, link: String? = nil) {
        self.path = path
        self.noteID = noteID
        self.kind = kind
        self.template = template
        self.cursor = cursor
        self.rule = rule
        self.link = link
    }

    /// From an op result (`path` for note.create, `note` for the
    /// promotions) and, for the executor, the op's steps.
    public static func from(result v: JV?, steps: JV? = nil) -> TemplateCreated? {
        func str(_ k: GS) -> String? { v?[k].flatMap { $0.isStr && !$0.s.isEmpty ? $0.s.str : nil } }
        guard let path = str("path") ?? str("note") else { return nil }
        let created = steps?.arr.first { $0["create"]?.b == true } ?? steps?.arr.first
        let id = created?["id"].flatMap { $0.isStr && !$0.s.isEmpty ? $0.s.str : nil }
        var cursor: Int?
        if let c = v?["cursor"], c.isNum { cursor = Int(c.n) }
        return TemplateCreated(path: path, noteID: id, kind: str("kind"), template: str("template"), cursor: cursor,
                               rule: v?["rule"].flatMap { $0.isStr ? $0.s.str : nil }, link: str("link"))
    }

    /// " · modelo Projeto · regra da pasta Projetos" (empty when neither
    /// applied).
    public var appliedSuffix: String {
        var out = ""
        if let template { out += " · " + L("templates.applied.template", TemplateRules.displayName(template)) }
        if let rule { out += " · " + L("templates.rule_suffix", rule.isEmpty ? L("templates.root") : rule) }
        return out
    }
}

// MARK: - Planning context

/// The ctx live and local runners hand the template planners
/// (SPEC-TEMPLATES §4.1): the book's settings, its name and the clock.
public enum TemplateContext {
    /// `YYYY-MM-DDTHH:MM:SS` in `timeZone` (ctx.now).
    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// A planning context: `frontmatter` is `inline` for whole files
    /// (local books) and `external` for server bodies.
    public static func make(settings: BookDateSettings, book: String, kind: String = "markdown",
                            frontmatter: String, meta: JV? = nil, path: String = "", linkStyle: LinkFormat = .markdown,
                            now: Date = Date(), timeZone: TimeZone = .current, seed: String = ULID.make()) -> OpCtx {
        let stamp = clock(now, timeZone: timeZone)
        let ctx = OpCtx(kind: GS(kind), frontmatter: GS(frontmatter), meta: meta, today: GS(String(stamp.prefix(10))),
                        seed: GS(seed), path: GS(path), linkStyle: linkStyle == .wiki ? "wiki" : "")
        settings.fill(ctx)
        ctx.now = GS(stamp)
        ctx.book = GS(book)
        return ctx
    }
}

// MARK: - The task under the caret

public enum TaskAtCaret {
    /// The 1-based line holding UTF-16 offset `offset`.
    public static func line(ofUTF16 offset: Int, in text: String) -> Int {
        var line = 1
        var i = 0
        for u in text.utf16 {
            if i >= offset { break }
            if u == 10 { line += 1 }
            i += 1
        }
        return line
    }

    /// The `task.*` address (SPEC-OPS §5.2) of the task on the caret's
    /// line, or nil when that line is not a task the op grammar
    /// addresses (`Space t n`, `Space t t`).
    public static func address(in text: String, caret: Int) -> JV? {
        let line = line(ofUTF16: max(0, caret), in: text)
        guard let out = try? Ops.run("note.outline", GS(text), nil, OpCtx(frontmatter: "inline")),
              let tasks = out.result?["tasks"]?.arr else { return nil }
        return tasks.first { Int($0["line"]?.n ?? -1) == line }?["addr"]
    }
}

// MARK: - Local books (whole files)

/// A multi-note plan lowered to file writes: new files (create-only) and
/// rewrites of existing notes as sequential edit lists for their live
/// path (one `lumi:op` transaction in an open editor).
public struct LocalOpPlan: Sendable {
    public struct Create: Equatable, Sendable {
        public var path: String
        public var text: String

        public init(path: String, text: String) {
            self.path = path
            self.text = text
        }
    }

    public struct Rewrite: Equatable, Sendable {
        public var path: String
        public var before: String
        public var after: String
        /// Sequential (apply in order) edits turning `before` into `after`.
        public var edits: [TextEdit]
        /// Sequential edits turning `after` back into `before`.
        public var inverse: [TextEdit]

        public init(path: String, before: String, after: String, edits: [TextEdit], inverse: [TextEdit]) {
            self.path = path
            self.before = before
            self.after = after
            self.edits = edits
            self.inverse = inverse
        }
    }

    public var creates: [Create] = []
    public var rewrites: [Rewrite] = []
    public var result: JV?

    public init(creates: [Create] = [], rewrites: [Rewrite] = [], result: JV? = nil) {
        self.creates = creates
        self.rewrites = rewrites
        self.result = result
    }
}

public enum LocalTemplateOps {
    /// Plan multi-note op `name` over a local book (`texts`: book path →
    /// whole file, the open notes' live text included). `ctx` should be
    /// inline. Throws `OpError`.
    public static func plan(_ name: String, args: JV, texts: [String: String], paths: [String], ctx: OpCtx) throws -> LocalOpPlan {
        ctx.frontmatter = "inline"
        // A model-2 book: the projects v2 planners own the issue writes.
        // (`roadmap.read` keeps v1's planner on a model-1 book.)
        if P2Local.ops.contains(name), let cfg = ctx.p2, cfg.isModel2 || name != "roadmap.read" {
            return try P2Local.plan(name, args: args, texts: texts, paths: paths, ctx: ctx, config: cfg)
        }
        var notes: [GS: NoteIn] = [:]
        for (p, t) in texts { notes[GS(p)] = NoteIn(text: GS(t)) }
        var all = Set(paths)
        for p in texts.keys { all.insert(p) }
        let out = try Ops.runMulti(name, MultiIn(notes: notes, paths: all.sorted().map { GS($0) }), args, ctx)
        var plan = LocalOpPlan(result: out.result)
        for st in out.steps {
            let path = st.note.str
            if !st.moveTo.isEmpty { throw OpError(code: "internal", message: "unexpected move step for \(path)") }
            if st.create {
                var text = try OpsEdits.applyWire("", st.edits)
                if let m = st.meta, !m.isEmpty { text = try foldMeta(text, m, ctx) }
                plan.creates.append(.init(path: path, text: text))
                continue
            }
            guard let before = texts[path] else { throw OpError(code: "not_found", message: "note \(path) not loaded") }
            var after = try OpsEdits.applyWire(before, st.edits)
            var edits = st.edits.reversed().map(\.textEdit)
            var inverse = st.inverse.reversed().map(\.textEdit)
            if let m = st.meta, !m.isEmpty {
                after = try foldMeta(after, m, ctx)
                edits = TextDiff.edit(from: before, to: after).map { [$0] } ?? []
                inverse = TextDiff.edit(from: after, to: before).map { [$0] } ?? []
            }
            if before == after { continue }
            plan.rewrites.append(.init(path: path, before: before, after: after, edits: edits, inverse: inverse))
        }
        return plan
    }

    /// A frontmatter patch an inline runner still got back: written into
    /// the file's YAML block through `note.meta.set` (inline).
    static func foldMeta(_ text: String, _ m: MetaPatch, _ ctx: OpCtx) throws -> String {
        let c = OpCtx(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)), today: ctx.today, seed: ctx.seed)
        let out = try Ops.run("note.meta.set", GS(text), m.jv, c)
        return try OpsEdits.applyWire(text, out.edits)
    }

    /// `template.list` over a local book.
    public static func list(texts: [String: String], paths: [String], ctx: OpCtx, folder: String? = nil) throws -> TemplateList {
        let args = JV.emptyObj()
        if let folder, !folder.isEmpty { args.set("folder", .str(folder)) }
        let p = try plan("template.list", args: args, texts: texts, paths: paths, ctx: ctx)
        return TemplateList.from(result: p.result)
    }

    /// The template note a `template.insert` names, read by the runner
    /// (§4.3): the first existing lookup candidate. Local books pass
    /// whole files (inline).
    public static func readTemplate(_ entry: TemplateEntry, text: String, meta: JV? = nil) -> TemplateNote {
        TemplateNote(path: GS(entry.path), text: GS(text), kind: entry.kind == "markdown" ? "" : GS(entry.kind), meta: meta)
    }
}

// MARK: - Folder rules (UI-side previews and checks)

/// Folder-rule helpers for the UI: which rule a create in a folder gets,
/// the file name a rule's pattern renders (preview), and the settings
/// check the Pastas form runs before saving.
///
/// UI helpers over the shared planner functions (`Ops.matchRule`,
/// `Ops.renderTemplate`, `Ops.ruleFileName`, `Ops.normalizeTemplateSettings`):
/// previews, the "does a rule apply" check and the settings form. The
/// planners decide every real create.
public enum TemplateRules {
    static func trimFolder(_ f: String) -> String {
        f.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }

    /// The index of the rule for a note created in `dir` (§3 MatchRule):
    /// the longest whole-segment folder prefix, the first on a tie; -1
    /// for none and inside the templates folder.
    public static func matchRule(_ rules: [FolderRule], dir: String, templatesFolder: String) -> Int {
        Ops.matchRule(rules, GS(trimFolder(dir)), GS(trimFolder(templatesFolder)))
    }

    /// The rule that names, fills or shapes a note created in `dir`, if
    /// any (a bare folder entry with nothing set does nothing).
    public static func shapingRule(_ settings: BookDateSettings, dir: String) -> FolderRule? {
        let i = matchRule(settings.rules, dir: dir, templatesFolder: settings.effectiveTemplatesFolder)
        guard i >= 0 else { return nil }
        let r = settings.rules[i]
        return r.template.isEmpty && r.name.isEmpty && r.kind.isEmpty ? nil : r
    }

    /// `Modelos/Sub/Ata.md` → `Sub/Ata` relative to the templates folder
    /// when it is inside, else the file stem.
    public static func displayName(_ path: String, templatesFolder: String = TemplatesConfig.defaultFolder.str) -> String {
        var p = path
        let tf = trimFolder(templatesFolder)
        if !tf.isEmpty, p.hasPrefix(tf + "/") { p = String(p.dropFirst(tf.count + 1)) }
        for ext in [".md", ".canvas"] where p.lowercased().hasSuffix(ext) { p = String(p.dropLast(ext.count)) }
        return p
    }

    // MARK: Rendering (preview)

    /// The values a preview renders with.
    public struct Vars: Equatable, Sendable {
        public var title: String
        public var date: String
        public var time: String
        public var book: String
        public var folder: String
        public var source: String
        public var task: String

        public init(title: String = "", date: String = "", time: String = "", book: String = "", folder: String = "",
                    source: String = "", task: String = "") {
            self.title = title
            self.date = date
            self.time = time
            self.book = book
            self.folder = folder
            self.source = source
            self.task = task
        }

        var templateVars: TemplateVars {
            TemplateVars(title: GS(title), date: GS(date), time: GS(time), book: GS(book), folder: GS(folder),
                         source: GS(source), task: GS(task))
        }

        /// Now in `timeZone`: date `YYYY-MM-DD`, time `HH:MM:SS`.
        public static func now(_ date: Date = Date(), timeZone: TimeZone = .current, title: String = "", book: String = "",
                               folder: String = "") -> Vars {
            let c = TemplateContext.clock(date, timeZone: timeZone)
            return Vars(title: title, date: String(c.prefix(10)), time: String(c.dropFirst(11)), book: book, folder: folder)
        }
    }

    /// A moment.js-subset format of `date` (YYYY-MM-DD) and `clock`
    /// (HH:MM[:SS], "" = none); nil when it needs a missing clock.
    public static func formatMoment(date: String, clock: String, _ format: String) -> String? {
        Ops.formatMoment(GS(date), GS(clock), GS(format))?.str
    }

    /// Renders placeholders for a preview through the shared renderer
    /// (`{{cursor}}` removed).
    public static func render(_ tpl: String, _ v: Vars) -> String {
        Ops.renderTemplate(tpl, v.templateVars).text
    }

    /// `SanitizeFileName` (§3).
    public static func sanitizeFileName(_ s: String) -> String { Ops.sanitizeFileName(GS(s)).str }

    /// The file name a rule's `name` pattern gives a note titled
    /// `v.title` (empty falls back to the sanitised title).
    public static func ruleFileName(_ pattern: String, _ v: Vars) -> String {
        Ops.ruleFileName(GS(pattern), v.templateVars).str
    }

    /// The book path a create of `typed` in `folder` should land on
    /// (preview): the rule's name pattern, the kind's extension.
    public static func previewPath(typed: String, folder: String, settings: BookDateSettings, template: TemplateEntry?,
                                   vars: Vars) -> (path: String, rule: FolderRule?) {
        let f = trimFolder(folder)
        let rule = shapingRule(settings, dir: f)
        var v = vars
        v.title = typed
        v.folder = f
        let base = rule.map { $0.name.isEmpty ? (sanitizeFileName(typed).isEmpty ? typed : sanitizeFileName(typed)) : ruleFileName($0.name.str, v) }
            ?? (sanitizeFileName(typed).isEmpty ? typed : sanitizeFileName(typed))
        let kind = template?.kind ?? (template == nil && rule?.kind == "canvas" ? "canvas" : "markdown")
        return ((f.isEmpty ? "" : f + "/") + base + (kind == "canvas" ? ".canvas" : ".md"), rule)
    }

    // MARK: Validation

    static func validBookPath(_ p0: String) -> Bool {
        let p = trimFolder(p0)
        if p.isEmpty { return true }
        if p.utf8.count > 256 || p.contains("\\") || p.contains("\0") || p.contains("\n") || p.contains("\r") { return false }
        for seg in p.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == "." || seg == ".." || seg.hasPrefix(".") { return false }
        }
        return true
    }

    /// Validates and normalises `templates.folder` and `rules` like
    /// `NormalizeTemplateSettings` (§3); the error is pt-BR and names the
    /// rule (1-based); the shared `Ops.normalizeTemplateSettings`.
    public static func normalize(folder: String, rules: [FolderRule]) -> Result<(folder: String, rules: [FolderRule]), RuleError> {
        do {
            let r = try Ops.normalizeTemplateSettings(GS(folder), rules)
            return .success((r.folder.str, r.rules))
        } catch let e as TemplateSettingsError {
            return .failure(RuleError(rule: e.rule, message: ptBR(e)))
        } catch {
            return .failure(RuleError(rule: -1, message: "\(error)"))
        }
    }

    /// The shared validator's reason in pt-BR (the form's copy).
    static func ptBR(_ e: TemplateSettingsError) -> String {
        let table: [(String, String)] = [
            ("invalid templates folder", L("templates.err.templates_folder")),
            ("at most 50 folder rules", L("templates.err.max_rules")),
            ("invalid folder", L("templates.err.folder")),
            ("duplicate folder", L("templates.err.duplicate")),
            ("invalid template path", L("templates.err.template_path")),
            ("invalid name pattern", L("templates.err.name_pattern")),
            ("a .canvas template makes canvases", L("templates.err.canvas_template")),
            ("a canvas rule needs a .canvas template", L("templates.err.canvas_rule")),
            ("kind is note, board or canvas", L("templates.err.kind")),
            ("only one folder can be the promote target", L("templates.err.promote_target")),
        ]
        let reason = e.message.replacingOccurrences(of: #"^rule \d+: "#, with: "", options: .regularExpression)
        let pt = table.first { $0.0 == reason }?.1 ?? reason
        return e.rule >= 0 ? L("templates.err.rule_n", e.rule + 1, pt) : pt
    }

    public struct RuleError: Error, Equatable, Sendable {
        /// 0-based rule index, -1 for the folder or the list.
        public var rule: Int
        public var message: String
    }
}

// MARK: - Hooks

/// A board card the user wants promoted to a note (card detail "Promover
/// a nota…"): the host finds the board, asks for a template and runs
/// `card.promote`.
public struct CardPromoteRequest: @unchecked Sendable {
    /// The board's text when asked (identifies the pane).
    public var boardText: String
    /// The card's content address (SPEC-OPS §5.1).
    public var card: JV
    /// The card's title (tokens removed), for the picker.
    public var title: String

    public init(boardText: String, card: JV, title: String) {
        self.boardText = boardText
        self.card = card
        self.title = title
    }
}

/// App-wide hooks of the templates layer (the host installs them once).
@MainActor
public enum TemplateHooks {
    /// The card detail's "Promover a nota…".
    public static var onPromoteCard: ((CardPromoteRequest) -> Void)?
}
