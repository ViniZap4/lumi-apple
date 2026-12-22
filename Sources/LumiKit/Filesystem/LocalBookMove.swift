import Foundation

/// Renames and moves in a local book: a note or a folder goes to another
/// path and the links follow (SPEC-OPS §7.8). Open notes are saved first and
/// then take their file's new text, frontmatter included. What moves is the
/// file, before any text is written: a move that fails changes nothing.
@MainActor
public struct LocalBookMove {
    public enum Failure: Swift.Error, Equatable, LocalizedError {
        /// Notes with text that could not be saved, or in conflict.
        case busy([String])
        case changing, missing, invalidPath, intoItself
        /// The book on screen is another one now.
        case left
        /// "Desfazer" with another book open; this is the one it needs.
        case otherBook(String)
        case exists(String)
        case op(String)
        case io(String)
        /// Only the case changes, and this disk does not do that.
        case caseOnly(String)
        /// A rename stopped half way: everything is in this hidden item.
        case stranded(String)

        public var errorDescription: String? {
            switch self {
            case let .busy(notes): return L("links.move.busy", LocalBookMove.list(notes))
            case .changing: return L("links.move.changing")
            case .left: return L("links.move.left")
            case let .otherBook(name): return L("links.move.undo_other_book", name)
            case .missing: return L("links.move.missing")
            case .invalidPath: return L("links.move.invalid_path")
            case .intoItself: return L("explorer.error.into_itself")
            case let .exists(p): return L("links.move.exists", p)
            case let .op(m), let .io(m): return m
            case let .caseOnly(p): return L("links.move.case_only", p)
            case let .stranded(p): return L("links.move.stranded", p)
            }
        }
    }

    /// What was done, for the message and for "Desfazer".
    public struct Moved: Sendable {
        public var root: URL
        public var from: String, to: String
        /// Texts written, each at the path its note has now.
        public internal(set) var notes: [LinkPlan.NoteEdits] = []
        /// Notes whose links should have changed and did not.
        public internal(set) var missed: [String] = []
        /// Notes too large, or not readable, to look for links in.
        public internal(set) var unread: [String] = []
        /// Folders made for it, the outermost first.
        var made: [URL] = []

        public var links: Int { notes.reduce(0) { $0 + $1.links } }
        /// The title in the note's header is another one now.
        public internal(set) var retitled = false
        /// The title stays as it was: lumi cannot change a header it does
        /// not read as YAML.
        public internal(set) var titleKept = false
        /// Where it was and is on disk.
        public internal(set) var place: FileMove?
    }

    public let root: URL
    private let docs: () -> [EditorState]
    private let willReload: (EditorState, String) -> Void
    private let didMove: (EditorState) -> Void
    /// rename(2); tests give one that refuses.
    var renameItem: (String, String) -> Bool = { rename($0, $1) == 0 }

    /// `docs`: the open notes of every window, whatever book they are of.
    /// `willReload` is told before a note's buffer takes another text, and
    /// `didMove` that an open note's file is another one: nobody may get it
    /// for the path it was opened at.
    public init(root: URL, docs: @escaping () -> [EditorState], willReload: @escaping (EditorState, String) -> Void = { _, _ in },
                didMove: @escaping (EditorState) -> Void = { _ in }) {
        (self.root, self.docs, self.willReload, self.didMove) = (root, docs, willReload, didMove)
    }

    /// At most three names, then how many more.
    public nonisolated static func list(_ paths: [String]) -> String {
        let names = paths.prefix(3).map(NoteTree.stem).joined(separator: ", ")
        return paths.count > 3 ? L("links.move.and_more", names, paths.count - 3) : names
    }

    // MARK: Notes

    /// Whether the move can be made, asked before the person is.
    public func check(_ from: String, to: String) throws {
        _ = try places(from, to)
        try settle(from)
    }

    public func planNote(_ from: String, to: String, relink: LinkOps.Relink) throws -> LinkPlan {
        try Self.plan(root: root, from: from, to: to, relink: relink).plan
    }

    /// `title` goes into the note's frontmatter, in the same undo.
    public func moveNote(_ from: String, to: String, relink: LinkOps.Relink = .all, title: String? = nil) throws -> Moved {
        try check(from, to: to)
        var (plan, unread) = try Self.plan(root: root, from: from, to: to, relink: relink)
        let own = plan.notes.firstIndex { $0.path == from }
        let titleKept = title.flatMap { t in own.map { FileOperations.keepsTitle(plan.notes[$0].before, t) } } ?? false
        if let title, let own { plan.notes[own].retitle(title) }
        var out = try apply(plan, unread, from, to)
        out.retitled = own.map { plan.notes[$0].hasNewTitle } == true && out.notes.contains { $0.path == to }
        out.titleKept = titleKept
        return out
    }

    // MARK: Folders

    /// The plan is made off the main thread. A note saved meanwhile makes
    /// another one.
    public func moveFolder(_ from: String, to: String, while valid: () -> Bool = { true }) async throws -> Moved {
        try check(from, to: to)
        for _ in 0..<3 {
            let root = root
            let (plan, unread) = try await Task.detached(priority: .userInitiated) { try Self.plan(root: root, from: from, to: to, relink: nil) }.value
            guard valid() else { throw Failure.left }
            if try !settle(from) { return try apply(plan, unread, from, to) }
        }
        throw Failure.changing
    }

    // MARK: Undo

    /// An undo is for the book it was made in, and only while that one is
    /// open: the same paths may be other notes in the next.
    public nonisolated static func requireOpen(_ root: URL, named name: String, open: URL?) throws {
        guard open?.standardizedFileURL.path == root.standardizedFileURL.path else { throw Failure.otherBook(name) }
    }

    /// Puts it back. Returns the notes whose text is not the one written
    /// then, or could not be written, and was left.
    public func undo(_ m: Moved, open book: URL?, named name: String) throws -> (place: FileMove?, left: [String]) {
        try Self.requireOpen(m.root, named: name, open: book)
        try check(m.to, to: m.from)
        let place = m.from == m.to ? nil : try relocate(m.to, to: m.from).place
        // Only the ones left empty go.
        for d in m.made.reversed() { rmdir(d.path) }
        return (place, m.notes.filter { !write(Self.moved($0.path, m.to, m.from), $0.inverse, before: $0.after) }.map { Self.moved($0.path, m.to, m.from) })
    }

    // MARK: A rename that stopped half way

    /// What a folder is called between the two steps of a rename, on a disk
    /// that cannot do it in one. The name it had comes after.
    public nonisolated static let halfway = ".lumi-moving-"

    /// The attribute an item carries between the two steps, saying the name
    /// it had: nothing without it is lumi's to rename.
    private nonisolated static let mark = "org.lumi.moving"

    /// Whether lumi left the item at `url` half way of a rename, and not
    /// somebody who likes the name.
    public nonisolated static func isHalfway(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(halfway) else { return false }
        var b = [UInt8](repeating: 0, count: 1024)
        let n = getxattr(url.path, mark, &b, b.count, 0, XATTR_NOFOLLOW)
        return n > 0 && String(decoding: b[..<n], as: UTF8.self) == String(name.dropFirst(halfway.count))
    }

    static func setMark(_ url: URL, _ on: Bool) -> Bool {
        guard on else { return removexattr(url.path, mark, XATTR_NOFOLLOW) == 0 }
        let name = Array(url.lastPathComponent.utf8)
        return setxattr(url.path, mark, name, name.count, 0, XATTR_NOFOLLOW) == 0
    }

    /// Gives the item at `path` the name it had; a number after it when
    /// something has that name now. The name it got; nil: it is still there.
    @discardableResult
    public func recover(_ path: String) -> String? {
        let name = NoteTree.baseName(path), dir = NoteTree.dirOf(path)
        guard name.hasPrefix(Self.halfway), let to = try? BookPaths.place((dir.isEmpty ? "" : dir + "/") + name.dropFirst(Self.halfway.count), in: root, new: false)
        else { return nil }
        let from = to.deletingLastPathComponent().appendingPathComponent(name), free = FileOperations.uniqueURL(to)
        guard Self.isHalfway(from), (try? FileManager.default.moveItem(at: from, to: free)) != nil else { return nil }
        _ = Self.setMark(free, false)
        return free.lastPathComponent
    }

    // MARK: Steps

    /// `relink` nil: `from` is a folder.
    private nonisolated static func plan(root: URL, from: String, to: String, relink: LinkOps.Relink?) throws -> (plan: LinkPlan, unread: [String]) {
        let scan = LinkOps.scanLocalBook(root: root, always: relink == nil ? nil : from)
        // The disk may give `í` as two letters. Links are written with one,
        // as people type it, or every rename would touch the ones that read right.
        func composed(_ s: String) -> String { s.precomposedStringWithCanonicalMapping }
        let texts = Dictionary(scan.texts.map { (composed($0), (text: $1, meta: JV?.none)) }) { a, _ in a }
        let paths = scan.paths.map(composed), from = composed(from), to = composed(to)
        do {
            guard let relink else { return try (LinkOps.moveFolder(from, to: to, texts: texts, paths: paths), scan.unread) }
            guard let own = scan.texts[from] else { return (LinkPlan(notes: []), scan.unread) }
            if from == to { return (LinkPlan(notes: [.init(path: from, moveTo: nil, edits: [], inverse: [], before: own, after: own)]), []) }
            return try (LinkOps.move(from, to: to, relink: relink, texts: texts, paths: paths, inline: true), scan.unread)
        } catch let e as OpError {
            throw e.code == "conflict" ? Failure.exists(to) : .op(e.localizedMessage)
        }
    }

    private nonisolated static func moved(_ path: String, _ from: String, _ to: String) -> String {
        path == from ? to : path.hasPrefix(from + "/") ? to + path.dropFirst(from.count) : path
    }

    private func apply(_ plan: LinkPlan, _ unread: [String], _ from: String, _ to: String) throws -> Moved {
        var out = Moved(root: root, from: from, to: to, unread: unread.map { Self.moved($0, from, to) })
        if from != to { (out.made, out.place) = try relocate(from, to: to) }
        for var n in plan.changed {
            (n.path, n.moveTo) = (Self.moved(n.path, from, to), nil)
            if write(n.path, n.edits, before: n.before) { out.notes.append(n) } else { out.missed.append(n.path) }
        }
        return out
    }

    /// Saves what the open notes hold; true when that wrote a file. A note
    /// of `item` that stays unsaved or in conflict would lose text: refused.
    @discardableResult
    private func settle(_ item: String) throws -> Bool {
        let at = BookPaths.real(try BookPaths.place(item, in: root, new: false).path) ?? ""
        var wrote = false, busy: Set<String> = []
        for d in open() where d.isDirty || d.status == .conflict {
            if d.isDirty { d.save() }
            if !d.isUnsettled { wrote = true; continue }
            guard let p = Self.path(d), p == at || p.hasPrefix(at + "/") else { continue }
            busy.insert(p == at ? item : item + p.dropFirst(at.count))
        }
        guard busy.isEmpty else { throw Failure.busy(busy.sorted()) }
        return wrote
    }

    private func open() -> [EditorState] {
        var seen: Set<ObjectIdentifier> = []
        return docs().filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private static func path(_ d: EditorState) -> String? { d.noteURL.flatMap { BookPaths.real($0.path) } }

    /// Changes one file, only from the bytes the plan read. Its open notes
    /// take the new text; one with unsaved text keeps it, and nothing is
    /// written under it.
    private func write(_ path: String, _ edits: [TextEdit], before: String) -> Bool {
        guard let url = try? BookPaths.file(path, in: root) else { return false }
        let here = open().filter { Self.path($0) == url.path }
        guard !here.contains(where: \.isUnsettled) else { return false }
        guard NoteFile.replace(before, with: TextEdit.apply(edits, to: before), at: url) else { return false }
        for d in here {
            if let body = d.diskBody(vaultRoot: root) { willReload(d, body) }
            d.adoptDisk(vaultRoot: root)
        }
        return true
    }

    // MARK: On disk

    /// Both places, looked at on disk: hidden and empty folders count.
    private func places(_ from: String, _ to: String) throws -> (a: URL, b: URL) {
        let a = try BookPaths.place(from, in: root, new: false)
        guard let it = BookPaths.identity(a.path) else { throw Failure.missing }
        guard from != to else { return (a, a) }
        let b = try BookPaths.place(to, in: root, new: true)
        var up = b.deletingLastPathComponent()
        while up.path.count > 1 {
            if BookPaths.identity(up.path) == it { throw Failure.intoItself }
            up.deleteLastPathComponent()
        }
        if let there = BookPaths.identity(b.path), !(there == it && Self.sameName(a, b)) { throw Failure.exists(to) }
        return (a, b)
    }

    /// Two names a Mac's disk takes for one: `Notas` and `notas`.
    private static func sameName(_ a: URL, _ b: URL) -> Bool {
        a.deletingLastPathComponent().path == b.deletingLastPathComponent().path
            && a.lastPathComponent.compare(b.lastPathComponent, options: .caseInsensitive) == .orderedSame
    }

    /// Moves the item; open notes in it save to where it is now. Returns
    /// the folders made for it.
    private func relocate(_ from: String, to: String) throws -> (made: [URL], place: FileMove) {
        let (a, b) = try places(from, to), fm = FileManager.default
        let inside = open().compactMap { d in Self.path(d).flatMap { $0 == a.path || $0.hasPrefix(a.path + "/") ? (d, $0.dropFirst(a.path.count)) : nil } }
        var made: [URL] = [], up = b.deletingLastPathComponent()
        while BookPaths.identity(up.path) == nil, up.path.count > 1 {
            made.insert(up, at: 0)
            up.deleteLastPathComponent()
        }
        do {
            try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
            if BookPaths.identity(b.path) == nil {
                try fm.moveItem(at: a, to: b)
            } else if BookPaths.isNamed(b) {
                // Not the same name to this disk: two links to one file.
                throw Failure.exists(to)
            } else if !(renameItem(a.path, b.path) && BookPaths.isNamed(b)) {
                // Only the case changes. One rename does it, all or nothing;
                // for a disk that refuses, two, and `recover` in between.
                let mid = a.deletingLastPathComponent().appendingPathComponent(Self.halfway + a.lastPathComponent)
                // A disk that keeps no marks could not tell it from a name
                // somebody gave.
                guard Self.setMark(a, true) else { throw Failure.caseOnly(b.lastPathComponent) }
                defer { for u in [a, b] { _ = Self.setMark(u, false) } }
                try fm.moveItem(at: a, to: mid)
                do { try fm.moveItem(at: mid, to: b) } catch {
                    do { try fm.moveItem(at: mid, to: a) } catch { throw Failure.stranded(mid.lastPathComponent) }
                    throw error
                }
            }
        } catch {
            for d in made.reversed() { rmdir(d.path) }
            throw error as? Failure ?? .io(error.localizedDescription)
        }
        for (d, rest) in inside {
            d.fileMoved(to: URL(fileURLWithPath: b.path + rest), from: from + rest, as: to + rest)
            didMove(d)
        }
        return (made, FileMove(from: a.path, to: b.path))
    }
}

/// A file or folder that has another place on disk. Every book it is in calls
/// it something else: the one it was moved in, one inside that, one around.
public struct FileMove: Sendable, Equatable {
    var from: String, to: String

    var back: FileMove { FileMove(from: to, to: from) }

    /// Where the note `path` of the book at `root` is now, by that book;
    /// nil: it did not move, or not to a place in that book. The letter case
    /// may be another one than the disk's.
    public func path(_ path: String, in root: URL) -> String? {
        guard let base = BookPaths.real(root.path) else { return nil }
        let old = base.split(separator: "/") + path.split(separator: "/"), a = from.split(separator: "/")
        guard old.count >= a.count, zip(old, a).allSatisfy({ $0.compare($1, options: .caseInsensitive) == .orderedSame }) else { return nil }
        let new = ([to] + old[a.count...].map(String.init)).joined(separator: "/")
        // On a disk that tells `A` from `a`, the other one is still there.
        if !zip(old, a).allSatisfy(==), let there = BookPaths.identity(base + "/" + path), there != BookPaths.identity(new) { return nil }
        return Self.path(of: new, in: root)
    }

    /// What the book at `root` calls the file at `file`, spelled as the disk
    /// does: two spellings would be two buffers. nil: it is not in it.
    public static func path(of file: String, in root: URL) -> String? {
        guard let base = BookPaths.real(root.path) else { return nil }
        let url = URL(fileURLWithPath: file)
        var at = file
        if let id = BookPaths.identity(file) {
            // A link is itself, not what it points at.
            let real = BookPaths.real(file) ?? file
            at = BookPaths.identity(real) == id ? real : (BookPaths.real(url.deletingLastPathComponent().path) ?? "") + "/" + url.lastPathComponent
        }
        return at.hasPrefix(base + "/") ? String(at.dropFirst(base.count + 1)) : nil
    }
}

/// Where a book-relative path is on disk, never outside the book.
enum BookPaths {
    static func real(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    struct Identity: Equatable { var device: dev_t, file: ino_t }

    /// The item itself, not what a link points at; nil: nothing there.
    static func identity(_ path: String) -> Identity? {
        var s = stat()
        return lstat(path, &s) == 0 ? Identity(device: s.st_dev, file: s.st_ino) : nil
    }

    /// Whether the disk spells the item's name this way, case included.
    static func isNamed(_ url: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path))?.contains(url.lastPathComponent) == true
    }

    /// The place of `path`: its folder with symlinks followed, inside the
    /// book and in nothing hidden (`.lumi`, `.git`), then its name as it is.
    /// `new`: a name lumi could not open again is refused too.
    static func place(_ path: String, in root: URL, new: Bool) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\0") }), let base = real(root.path),
              !new || !path.hasPrefix("~") && !path.contains("\\") else { throw LocalBookMove.Failure.invalidPath }
        var dir = base
        for p in parts.dropLast() {
            let next = dir + "/" + p
            guard let r = real(next) else {
                // A link to nowhere is not a folder to be made.
                guard new, identity(next) == nil else { throw LocalBookMove.Failure.invalidPath }
                dir = next
                continue
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: r, isDirectory: &isDir), isDir.boolValue, isInside(r, base) else { throw LocalBookMove.Failure.invalidPath }
            dir = r
        }
        return URL(fileURLWithPath: dir + "/" + parts.last!)
    }

    /// The file that holds a note's text; a linked one too, inside the book.
    static func file(_ path: String, in root: URL) throws -> URL {
        let at = try place(path, in: root, new: false)
        guard let r = real(at.path), let base = real(root.path), isInside(r, base) else { throw LocalBookMove.Failure.invalidPath }
        return URL(fileURLWithPath: r)
    }

    private static func isInside(_ p: String, _ base: String) -> Bool {
        p == base || p.hasPrefix(base + "/") && !p.dropFirst(base.count + 1).split(separator: "/").contains { $0.hasPrefix(".") }
    }
}
