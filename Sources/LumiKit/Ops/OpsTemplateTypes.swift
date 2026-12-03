import Foundation

// templates.go (types): the book settings `templates` and `rules` and the
// template a single-note op names (docs/SPEC-TEMPLATES.md §3, §4.1).

/// The book setting `templates`.
public struct TemplatesConfig: Equatable, Sendable {
    public var folder: GS
    public init(folder: GS = "") { self.folder = folder }

    /// The templates folder of a book that never chose one.
    public static let defaultFolder: GS = "Modelos"

    public static func from(_ v: JV?) -> TemplatesConfig? {
        guard let v, v.isObj else { return nil }
        return TemplatesConfig(folder: v["folder"]?.strOr("") ?? "")
    }

    public var jv: JV { .obj(["folder": .str(folder)]) }
}

/// One entry of the book setting `rules`.
public struct FolderRule: Equatable, Hashable, Sendable {
    /// Book-relative folder ("" = the book root, matches every note).
    public var folder: GS
    /// Book path of the template new notes in the folder use.
    public var template: GS
    /// Renders the file name ({{title}} = the name typed).
    public var name: GS
    /// note | board | canvas ("" = none).
    public var kind: GS
    /// The default folder of promoted tasks.
    public var promoteTarget: Bool

    /// The most rules a book may hold.
    public static let maxRules = 50

    public init(folder: GS, template: GS = "", name: GS = "", kind: GS = "", promoteTarget: Bool = false) {
        self.folder = folder
        self.template = template
        self.name = name
        self.kind = kind
        self.promoteTarget = promoteTarget
    }

    public static func from(_ v: JV?) -> FolderRule? {
        guard let v, v.isObj else { return nil }
        return FolderRule(folder: v["folder"]?.strOr("") ?? "", template: v["template"]?.strOr("") ?? "",
                          name: v["name"]?.strOr("") ?? "", kind: v["kind"]?.strOr("") ?? "",
                          promoteTarget: v["promote_target"]?.isBool == true && v["promote_target"]?.b == true)
    }

    public static func list(_ v: JV?) -> [FolderRule] {
        guard let v, v.isArr else { return [] }
        return v.arr.compactMap { from($0) }
    }

    public var jv: JV {
        let o = JV.obj(["folder": .str(folder)])
        if !template.isEmpty { o.set("template", .str(template)) }
        if !name.isEmpty { o.set("name", .str(name)) }
        if !kind.isEmpty { o.set("kind", .str(kind)) }
        if promoteTarget { o.set("promote_target", .bool(true)) }
        return o
    }
}

/// A template handed to a single-note planner (template.insert): the
/// runner reads the note the args name.
public struct TemplateNote: @unchecked Sendable {
    public var path: GS
    public var text: GS
    public var kind: GS
    /// External-mode frontmatter (JSON object) or nil.
    public var meta: JV?

    public init(path: GS, text: GS, kind: GS = "", meta: JV? = nil) {
        self.path = path
        self.text = text
        self.kind = kind
        self.meta = meta
    }

    public static func from(_ v: JV?) -> TemplateNote? {
        guard let v, v.isObj else { return nil }
        return TemplateNote(path: v["path"]?.strOr("") ?? "", text: v["text"]?.strOr("") ?? "",
                            kind: v["kind"]?.strOr("") ?? "", meta: v["meta"].flatMap { $0.isObj ? $0 : nil })
    }
}
