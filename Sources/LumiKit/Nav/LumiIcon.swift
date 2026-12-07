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
        }
    }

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
                if fm.contains("lumi-view: table") { return .viewTable }
                if fm.contains("lumi: project") { return .project }
                if fm.contains("lumi-view: calendar") { return .viewCalendar }
            }
        }
        return .note
    }

    private static func frontmatter(_ text: String) -> String? {
        guard text.hasPrefix("---\n") else { return nil }
        let body = text.dropFirst(4)
        guard let end = body.range(of: "\n---") else { return nil }
        return String(body[..<end.lowerBound])
    }
}

public extension BookDateSettings {
    /// The daily-notes folder, for the `note.daily` icon rule.
    var dailyFolderForIcons: String { daily.folder.str }
    /// The templates folder (default `Modelos`), for `note.template`.
    var templatesFolderForIcons: String { templatesFolder.isEmpty ? "Modelos" : templatesFolder }
}
