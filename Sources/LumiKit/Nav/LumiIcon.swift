import Foundation

/// The per-type icon registry (SPEC-NAVEGACAO §6): one id per kind of
/// thing, one SF Symbol per id. The raw values are the contract
/// (`spec/vectors/icons/icons.json`); the drawing is Apple's.
public enum LumiIcon: String, CaseIterable, Sendable {
    case note = "note"
    case noteDaily = "note.daily"
    case noteTemplate = "note.template"
    case folder = "folder"
    case book = "book"
    case bookBound = "book.bound"
    case bookMirror = "book.mirror"
    case project = "project"
    case projectOverview = "project.overview"
    case issueEpic = "issue.epic"
    case issueFeature = "issue.feature"
    case issueTask = "issue.task"
    case issueBug = "issue.bug"
    case issueChore = "issue.chore"
    case issueUnknown = "issue.unknown"
    case issueHotfix = "issue.hotfix"
    case issueTest = "issue.test"
    case issueDocs = "issue.docs"
    case cycle = "cycle"
    case release = "release"
    case canvas = "canvas"
    case board = "board"
    case viewTable = "view.table"
    case viewCalendar = "view.calendar"
    case sheet = "sheet"
    case slides = "slides"
    case attachmentImage = "attachment.image"
    case attachmentPdf = "attachment.pdf"
    case attachmentAudio = "attachment.audio"
    case attachmentVideo = "attachment.video"
    case attachmentArchive = "attachment.archive"
    case attachmentOther = "attachment.other"
    case linkExternal = "link.external"
    case linkNote = "link.note"
    // issue links (SPEC-PROJECTS §3.4, LUMI-345): the link colour, no tone of their own
    case linkCommit = "link.commit"
    case linkPR = "link.pr"
    case linkRepo = "link.repo"
    // Folder variants (SPEC-CORES-TIPOS §7.2): decoration on a folder row.
    case folderStar = "folder.star"
    case folderArchive = "folder.archive"
    case folderInbox = "folder.inbox"
    case folderPeople = "folder.people"
    case folderCode = "folder.code"
    case folderMedia = "folder.media"
    case folderJournal = "folder.journal"

    /// The SF Symbol (monochrome, 13 pt in rows).
    public var symbolName: String {
        switch self {
        case .note: return "doc.text"
        case .noteDaily: return "calendar"
        case .noteTemplate: return "doc.on.doc"
        case .folder: return "folder"
        case .book: return "books.vertical"
        case .bookBound: return "books.vertical.fill"
        case .bookMirror: return "rectangle.on.rectangle"
        case .project: return "square.stack.3d.up"
        case .projectOverview: return "square.grid.2x2"
        case .issueEpic: return "flag"
        case .issueFeature: return "sparkles"
        case .issueTask: return "checkmark.circle"
        case .issueBug: return "ladybug"
        case .issueChore: return "wrench.and.screwdriver"
        case .issueUnknown: return "circle.dashed"
        case .issueHotfix: return "flame"
        case .issueTest: return "testtube.2"
        case .issueDocs: return "book.pages"
        case .cycle: return "arrow.triangle.2.circlepath"
        case .release: return "tag"
        case .canvas: return "rectangle.connected.to.line.below"
        case .board: return "rectangle.split.3x1"
        case .viewTable: return "tablecells"
        case .viewCalendar: return "calendar.day.timeline.left"
        case .sheet: return "tablecells.badge.ellipsis"
        case .slides: return "rectangle.on.rectangle.angled"
        case .attachmentImage: return "photo"
        case .attachmentPdf: return "doc.richtext"
        case .attachmentAudio: return "waveform"
        case .attachmentVideo: return "film"
        case .attachmentArchive: return "archivebox"
        case .attachmentOther: return "paperclip"
        case .linkExternal: return "arrow.up.right.square"
        case .linkNote: return "link"
        case .linkCommit: return "smallcircle.filled.circle"
        case .linkPR: return "arrow.triangle.merge"
        case .linkRepo: return "books.vertical"
        case .folderStar: return "star"
        case .folderArchive: return "archivebox.fill"
        case .folderInbox: return "tray"
        case .folderPeople: return "person.2"
        case .folderCode: return "chevron.left.forwardslash.chevron.right"
        case .folderMedia: return "photo.on.rectangle"
        case .folderJournal: return "book.closed"
        }
    }

    /// The default tone of the kind this icon draws (SPEC-CORES-TIPOS §4,
    /// §5.1): a tone **name** the theme resolves, never a colour.
    public var tone: String {
        switch self {
        case .note, .book, .bookBound, .bookMirror, .viewTable, .viewCalendar, .issueDocs: return "ink"
        case .noteDaily, .cycle, .issueTest: return "info"
        case .noteTemplate, .folder, .issueChore, .issueUnknown, .linkNote,
             .attachmentImage, .attachmentPdf, .attachmentAudio, .attachmentVideo, .attachmentArchive, .attachmentOther,
             .folderStar, .folderArchive, .folderInbox, .folderPeople, .folderCode, .folderMedia, .folderJournal: return "muted"
        case .project, .issueTask: return "primary"
        case .projectOverview, .slides, .issueFeature: return "accent"
        case .release, .sheet: return "success"
        case .canvas, .issueEpic: return "secondary"
        case .board: return "warning"
        case .issueBug: return "danger"
        case .issueHotfix: return "danger-strong"
        case .linkExternal, .linkCommit, .linkPR, .linkRepo: return "ink"
        }
    }

    /// Whether this is a folder icon (the plain folder or a §7.2 variant).
    public var isFolder: Bool { self == .folder || rawValue.hasPrefix("folder.") }

    /// Accessible label: the type's name.
    public var label: String { L("nav.icon.\(rawValue)") }

    /// Attachment kind by extension (case-insensitive; unknown = other).
    public static func attachment(forExtension ext: String) -> LumiIcon {
        switch ext.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "avif": return .attachmentImage
        case "pdf": return .attachmentPdf
        case "mp3", "m4a", "wav", "ogg", "flac": return .attachmentAudio
        case "mp4", "mov", "webm", "mkv": return .attachmentVideo
        case "zip", "tar", "gz", "tgz", "7z": return .attachmentArchive
        default: return .attachmentOther
        }
    }

    /// An issue type id (`bug`, `feature`…) resolved against the book's
    /// registry; an unregistered id is `issue.unknown`.
    public static func issue(type: String?) -> LumiIcon {
        switch (type ?? "").lowercased() {
        case "epic": return .issueEpic
        case "feature": return .issueFeature
        case "task": return .issueTask
        case "bug": return .issueBug
        case "chore": return .issueChore
        case "hotfix": return .issueHotfix
        case "test", "teste": return .issueTest
        case "docs": return .issueDocs
        default: return .issueUnknown
        }
    }

    /// The icon of a note path (and, when known, its text): canvas, board,
    /// template folder, daily folder, table view, project, attachment.
    public static func forPath(_ path: String, text: String? = nil, dailyFolder: String? = nil,
                               templatesFolder: String = "Modelos") -> LumiIcon {
        let lower = path.lowercased()
        let ext = (path as NSString).pathExtension
        if lower.hasSuffix(".canvas") { return .canvas }
        if !ext.isEmpty, !["md", "markdown", "mdown", "txt"].contains(ext.lowercased()) { return attachment(forExtension: ext) }
        if path.hasPrefix(templatesFolder + "/") { return .noteTemplate }
        if let dailyFolder, !dailyFolder.isEmpty, path.hasPrefix(dailyFolder + "/") { return .noteDaily }
        if let text {
            if NoteKind.isKanban(text) { return .board }
            if let fm = frontmatter(text) {
                let kv = frontmatterScalars(fm)
                switch kv["lumi"] {
                case "project": return kv["scope"] == "all" ? .projectOverview : .project
                case "issue": return issue(type: kv["type"])
                case "cycle": return .cycle
                case "release": return .release
                case "sheet": return .sheet
                case "slides": return .slides
                default: break
                }
                if kv["lumi-view"] == "table" { return .viewTable }
                if kv["lumi-view"] == "calendar" { return .viewCalendar }
            }
        }
        return .note
    }

    /// Top-level `key: value` pairs of a frontmatter block (scalars only,
    /// quotes stripped). Cheap: one pass over the lines, no YAML parse.
    static func frontmatterScalars(_ fm: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in fm.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let c = line.firstIndex(of: ":"), let f = line.first, f != " ", f != "-", f != "\t" else { continue }
            let key = String(line[..<c])
            var v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if v.count >= 2, let q = v.first, q == "\"" || q == "'", v.last == q { v = String(v.dropFirst().dropLast()) }
            if !v.isEmpty, out[key] == nil { out[key] = v }
        }
        return out
    }

    private static func frontmatter(_ text: String) -> String? {
        guard text.hasPrefix("---\n") else { return nil }
        let body = text.dropFirst(4)
        // A head read cut mid-frontmatter still yields its leading keys.
        guard let end = body.range(of: "\n---") else { return String(body) }
        return String(body[..<end.lowerBound])
    }
}

public extension BookDateSettings {
    /// The daily-notes folder, for the `note.daily` icon rule.
    var dailyFolderForIcons: String { daily.folder.str }
    /// The templates folder (default `Modelos`), for `note.template`.
    var templatesFolderForIcons: String { templatesFolder.isEmpty ? "Modelos" : templatesFolder }
}
