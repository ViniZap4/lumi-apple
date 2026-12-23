import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// One program keeps a mirror folder (SPEC-LIVROS §2.3.1). The mark is
/// `<book>/.lumi/mirror.json`. This app writes none, so any mark it finds is
/// another program's, or came with a copy of a folder: a copy is nobody's.
public enum MirrorKeeper {
    public static let markPath = ".lumi/mirror.json"

    /// A folder of `books.yaml` that another program keeps.
    public struct Row: Sendable, Hashable {
        public var keeper: String
        public var path: String
        public init(keeper: String, path: String) { (self.keeper, self.path) = (keeper, path) }
    }

    public struct Found: Error, Sendable, Equatable {
        public enum Place: Sendable, Equatable { case same, above, inside }
        public var place: Place
        /// The name in the mark or the row; "" when it could not be read.
        public var keeper: String

        /// Why the folder is not linked here. No path, and never the name as
        /// written in the file: anything can write there.
        public var message: String {
            switch place {
            case .same: L("books.keeper.folder", MirrorKeeper.name(keeper))
            case .above: L("books.keeper.above", MirrorKeeper.name(keeper))
            case .inside: L("books.keeper.inside", MirrorKeeper.name(keeper))
            }
        }
    }

    public static func name(_ keeper: String) -> String {
        switch keeper {
        case DeviceLink.tuiClient: L("books.keeper.name.tui")
        case DeviceLink.desktopClient: L("books.keeper.name.desktop")
        case DeviceLink.appClient: L("books.keeper.name.apple")
        default: L("books.keeper.name.other")
        }
    }

    /// Who else keeps `folder`, a folder above it or (`deep`) one inside it:
    /// the marks first, then the rows. Reads the disk; not for the main actor.
    public static func other(_ folder: URL, rows: [Row], deep: Bool) -> Found? {
        let root = real(folder)
        if let k = mark(root, certain: true) { return Found(place: .same, keeper: k) }
        var up = root as NSString
        while up.length > 1 {
            up = up.deletingLastPathComponent as NSString
            if let k = mark(up as String, certain: false) { return Found(place: .above, keeper: k) }
        }
        for r in rows {
            let path = real(URL(fileURLWithPath: expandHomeRelative(r.path), isDirectory: true))
            if path == root { return Found(place: .same, keeper: r.keeper) }
            if contains(path, root) { return Found(place: .above, keeper: r.keeper) }
            if contains(root, path) { return Found(place: .inside, keeper: r.keeper) }
        }
        return deep ? inside(root) : nil
    }

    /// Links resolved, and the names as they are on the disk.
    static func real(_ url: URL) -> String {
        let plain = url.resolvingSymlinksInPath()
        return (try? plain.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? plain.path
    }

    static func contains(_ outer: String, _ inner: String) -> Bool {
        inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }

    private struct Mark: Decodable {
        var v: Int
        var keeper: String
    }

    /// The keeper named by the mark of `dir`; "" for one that cannot be read
    /// or is of a newer version; nil without a mark. `certain`: a mark that
    /// cannot be looked at counts as there (above the book the system may
    /// simply not let the app look).
    private static func mark(_ dir: String, certain: Bool) -> String? {
        let path = (dir as NSString).appendingPathComponent(markPath)
        var st = stat()
        guard lstat(path, &st) == 0 else { return !certain || errno == ENOENT || errno == ENOTDIR ? nil : "" }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size <= 65_536,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let m = try? JSONDecoder().decode(Mark.self, from: data), m.v == 1 else { return "" }
        return m.keeper
    }

    /// Links are not followed: neither the mirror nor the upload does.
    private static func inside(_ root: String) -> Found? {
        let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: root, isDirectory: true),
                                                  includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
        while let url = walk?.nextObject() as? URL {
            guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  v.isDirectory == true, v.isSymbolicLink != true else { continue }
            // `.git`, `.lumi`: never mirrored, and no book is kept there.
            if url.lastPathComponent.hasPrefix(".") { walk?.skipDescendants(); continue }
            if let k = mark(url.path, certain: true) { return Found(place: .inside, keeper: k) }
        }
        return nil
    }
}
