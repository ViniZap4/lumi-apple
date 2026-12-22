import Foundation

/// Folder styles (SPEC-CORES-TIPOS §7): the book setting
/// `explorer.folders`, a list of `{path, tone?, icon?, inherit?}`. Bound
/// books read it from `GET /api/vaults/:vault/settings` and write it with
/// `PATCH … {explorer: {folders}}` (`vault.manage`); local books keep it
/// in `<book>/.lumi/book.yaml`, edited in place (only the
/// `explorer.folders` node changes). Reads drop invalid entries one by
/// one; writes validate the whole list (`KindStyle.validateFolders`).
public enum FolderStyles {
    public typealias Entry = KindStyle.FolderEntry

    /// The picker's tone choices ("" = no tone of its own).
    public static let pickTones = ["", "ink", "muted", "primary", "secondary", "accent", "success", "warning", "danger", "info"]
    /// The closed icon set, in the §7.2 order (`folder` = the default).
    public static let icons = ["folder", "folder.star", "folder.archive", "folder.inbox", "folder.people",
                               "folder.code", "folder.media", "folder.journal"]

    // MARK: Wire

    /// The list as raw maps (what the validator and the wire take).
    public static func maps(_ list: [Entry]) -> [[String: Any]] {
        list.map { e in
            var m: [String: Any] = ["path": e.path]
            if let t = e.tone { m["tone"] = t }
            if let i = e.icon { m["icon"] = i }
            if let h = e.inherit { m["inherit"] = h }
            return m
        }
    }

    /// `ValidateFolderStyles` over the list (nil = valid).
    public static func validate(_ list: [Entry]) -> String? { KindStyle.validateFolders(maps(list)) }

    /// The read rule (§7.1): every invalid entry is dropped on its own;
    /// a repeated path keeps its first entry.
    public static func read(_ raw: [[String: Any]]) -> [Entry] {
        var out: [Entry] = []
        var seen = Set<String>()
        for e in raw {
            guard KindStyle.validateFolders([e]) == nil, let path = e["path"] as? String, seen.insert(path).inserted else { continue }
            let inherit = (e["inherit"] as? Bool) == false ? false : nil
            out.append(Entry(path: path, tone: e["tone"] as? String, icon: e["icon"] as? String, inherit: inherit))
        }
        return out
    }

    /// `explorer.folders` of a settings document (server JSON).
    public static func from(json v: JV?) -> [Entry] {
        guard let arr = v?["explorer"]?["folders"], arr.isArr else { return [] }
        return read(arr.arr.compactMap { $0.foundation as? [String: Any] })
    }

    // MARK: Edits

    /// The entry of `path` itself (its own style, not the inherited one).
    public static func own(_ list: [Entry], _ path: String) -> Entry? { list.first { $0.path == path } }

    /// The list with `path`'s entry replaced: `tone` nil/"" = no tone,
    /// `icon` nil/"folder" = no icon, `inherit` is stored only when false
    /// and the entry has a tone. An entry left with neither is removed
    /// (as is every entry when `clear`). Order kept; a new entry goes
    /// last. Throws the validation message.
    public static func set(_ list: [Entry], path rawPath: String, tone: String?, icon: String?, inherit: Bool = true,
                           clear: Bool = false) throws -> [Entry] {
        let path = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let t = (tone?.isEmpty ?? true) ? nil : tone
        let i = (icon == nil || icon == "folder" || icon == "") ? nil : icon
        let entry: Entry? = clear || (t == nil && i == nil) ? nil
            : Entry(path: path, tone: t, icon: i, inherit: !inherit && t != nil ? false : nil)
        var out = list
        if let at = out.firstIndex(where: { $0.path == path }) {
            if let entry { out[at] = entry } else { out.remove(at: at) }
        } else if let entry {
            out.append(entry)
        }
        if let msg = validate(out) { throw FolderStyleError.invalid(msg) }
        return out
    }

    /// The §7.4 rewrite of a folder move (`to`) or delete (`to == nil`).
    /// A moved entry whose new path already has an entry that did not
    /// move is dropped. `changed` is false when nothing was touched.
    public static func follow(_ list: [Entry], from: String, to: String?) -> (list: [Entry], changed: Bool) {
        let after = KindStyle.rewrite(list, from: from, to: to)
        guard let _ = to else { return (after, after.count != list.count) }
        var stay = Set<String>()
        var changed = false
        for (a, b) in zip(after, list) {
            if a.path == b.path { stay.insert(a.path) } else { changed = true }
        }
        guard changed else { return (list, false) }
        var out: [Entry] = []
        for (a, b) in zip(after, list) where !(a.path != b.path && stay.contains(a.path)) { out.append(a) }
        return (out, true)
    }

    /// Folders a book has, from its note / file paths ("pasta ausente").
    public static func existingFolders(_ paths: [String]) -> Set<String> {
        var out = Set<String>()
        for p in paths {
            let segs = p.split(separator: "/", omittingEmptySubsequences: false)
            guard segs.count > 1 else { continue }
            for n in 1..<segs.count { out.insert(segs[0..<n].joined(separator: "/")) }
        }
        return out
    }

    /// The crumb style of a folder segment (§7.5): its effective icon and
    /// tone when it has an entry of its own or inherits a tone; nil for
    /// an unstyled segment (text only).
    public static func crumb(_ path: String, _ folders: [Entry]) -> (icon: String, tone: String)? {
        guard !folders.isEmpty else { return nil }
        let p = path.precomposedStringWithCanonicalMapping
        let s = KindStyle.folderStyle(path: p, folders: folders)
        if folders.contains(where: { $0.path.precomposedStringWithCanonicalMapping == p }) { return s }
        return s.tone != "muted" ? s : nil
    }
}

public enum FolderStyleError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    public var description: String { if case let .invalid(m) = self { return m }; return "" }
}

/// The `s` picker's state (§7.5): two lines, Cor and Ícone; `h`/`l`
/// move within a line, `j`/`k` switch lines, `i` toggles "Aplicar às
/// subpastas", `x` clears, Enter applies, Esc reverts. `list` is the
/// book's list with the choice applied (the live preview and the write).
public struct FolderStylePick: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case handled, ignored, apply, clear, cancel }

    public let path: String
    /// 0 Cor, 1 Ícone.
    public var line = 0
    /// Index in `FolderStyles.pickTones`.
    public var tone = 0
    /// Index in `FolderStyles.icons`.
    public var icon = 0
    public var inherit = true
    /// The list when the picker opened (Esc returns to it).
    public let orig: [KindStyle.FolderEntry]

    public init(path: String, folders: [KindStyle.FolderEntry]) {
        self.path = path
        self.orig = folders
        if let own = FolderStyles.own(folders, path) {
            tone = own.tone.flatMap { FolderStyles.pickTones.firstIndex(of: $0) } ?? 0
            icon = own.icon.flatMap { FolderStyles.icons.firstIndex(of: $0) } ?? 0
            inherit = own.inherit != false
        }
    }

    public var toneID: String { FolderStyles.pickTones[tone] }
    public var iconID: String { FolderStyles.icons[icon] }

    /// The list with the choice applied (the original on a validation
    /// error).
    public var list: [KindStyle.FolderEntry] {
        (try? FolderStyles.set(orig, path: path, tone: toneID, icon: iconID, inherit: inherit)) ?? orig
    }

    /// What Enter writes: this folder's entry only, never the list the
    /// picker opened with.
    public var edit: FolderStyleEdit { .set(path: path, tone: toneID, icon: iconID, inherit: inherit) }

    /// The list after `x` (the entry removed).
    public var cleared: [KindStyle.FolderEntry] { orig.filter { $0.path != path } }

    /// Whether the choice differs from what is stored.
    public var changed: Bool { list != orig }

    /// The ancestor whose tone the folder inherits when it has no tone
    /// of its own (the "herda … de …" hint).
    public var inheritedFrom: (path: String, tone: String)? {
        guard toneID.isEmpty else { return nil }
        var segs = path.split(separator: "/", omittingEmptySubsequences: false)
        let l = list
        while segs.count > 1 {
            segs.removeLast()
            let p = segs.joined(separator: "/")
            if let e = l.first(where: { $0.path == p }), let t = e.tone, KindStyle.validTone(t) {
                return e.inherit == false ? nil : (p, t)
            }
        }
        return nil
    }

    /// One key (`h l j k i x` and the arrows, `enter`, `esc`/`q`).
    /// `readOnly`: only Enter / Esc close it.
    public mutating func key(_ k: String, readOnly: Bool = false) -> Outcome {
        guard let cmd = Self.command(for: k) else { return .ignored }
        switch cmd {
        case "folder.style.cancel": return .cancel
        case "folder.style.apply": return readOnly || !changed ? .cancel : .apply
        default: break
        }
        if readOnly { return .handled }
        switch cmd {
        case "cursor.left": step(-1)
        case "cursor.right": step(1)
        case "cursor.down": line = 1
        case "cursor.up": line = 0
        case "line.toggle": line = 1 - line
        case "folder.style.inherit": inherit.toggle()
        case "folder.style.clear":
            tone = 0; icon = 0; inherit = true
            return FolderStyles.own(orig, path) == nil ? .cancel : .clear
        default: return .ignored
        }
        return .handled
    }

    /// The `folderstyle` keymap context (SPEC-KEYMAP A6, vectors
    /// `km.folderstyle.*`): key → command id.
    public static func command(for k: String) -> String? {
        switch k {
        case "h", "left": return "cursor.left"
        case "l", "right": return "cursor.right"
        case "j", "down": return "cursor.down"
        case "k", "up": return "cursor.up"
        case "tab": return "line.toggle"
        case "i": return "folder.style.inherit"
        case "x": return "folder.style.clear"
        case "enter": return "folder.style.apply"
        case "esc", "q": return "folder.style.cancel"
        default: return nil
        }
    }

    mutating func step(_ d: Int) {
        if line == 0 {
            let n = FolderStyles.pickTones.count
            tone = (tone + d + n) % n
        } else {
            let n = FolderStyles.icons.count
            icon = (icon + d + n) % n
        }
    }
}
