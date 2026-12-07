import Foundation
import CryptoKit

/// Opening a loose file or folder, with no book (SPEC-NAVEGACAO §7). Pure
/// policy and byte-preserving text coding; the app opens the window.
public enum LooseFile {
    public static let extensions: Set<String> = ["md", "markdown", "mdown", "txt"]
    public static let maxBytes = 5 * 1024 * 1024

    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case missing
        case notSupported(String)
        case tooLarge
        case isDirectory

        public var description: String {
            switch self {
            case .missing: return L("nav.file.missing")
            case let .notSupported(ext): return L("nav.file.not_supported", ext.isEmpty ? "—" : ext)
            case .tooLarge: return L("nav.file.too_large")
            case .isDirectory: return L("nav.file.is_directory")
            }
        }
    }

    /// A vetted loose file.
    public struct Info: Equatable, Sendable {
        /// Symlinks resolved: the path shown and written.
        public var url: URL
        public var size: Int
        public var readOnly: Bool
        public var name: String { url.lastPathComponent }
        public var folder: URL { url.deletingLastPathComponent() }
    }

    /// Extension, size and symlink checks. Reads nothing from the file and
    /// lists no directory.
    public static func vet(_ url: URL, fm: FileManager = .default) throws(Refusal) -> Info {
        let real = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: real.path, isDirectory: &isDir) else { throw .missing }
        guard !isDir.boolValue else { throw .isDirectory }
        let ext = real.pathExtension.lowercased()
        guard extensions.contains(ext) else { throw .notSupported(ext) }
        let size = ((try? fm.attributesOfItem(atPath: real.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxBytes else { throw .tooLarge }
        return Info(url: real, size: size, readOnly: !fm.isWritableFile(atPath: real.path))
    }

    /// A relative markdown link inside the file's folder tree opens as
    /// another loose file; anything else is inert (wikilinks, absolute
    /// paths, `..` out of the tree, other types).
    public static func follow(href: String, from file: URL) -> URL? {
        guard !href.isEmpty, !href.hasPrefix("/"), !href.hasPrefix("~"), !href.contains("://"), !href.hasPrefix("#"),
              !href.hasPrefix("[[") else { return nil }
        let path = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        guard let decoded = path.removingPercentEncoding, extensions.contains((decoded as NSString).pathExtension.lowercased())
        else { return nil }
        let root = file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let target = root.appendingPathComponent(decoded).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return target.path.hasPrefix(prefix) ? target : nil
    }

    // MARK: Book match

    /// A path that is inside a registered local book opens in that book.
    public static func bookMatch(for url: URL, books: [(id: String, root: String)]) -> (book: String, relative: String)? {
        let real = url.standardizedFileURL.resolvingSymlinksInPath().path
        for b in books {
            var root = URL(fileURLWithPath: b.root).standardizedFileURL.resolvingSymlinksInPath().path
            if !root.hasSuffix("/") { root += "/" }
            if real.hasPrefix(root) { return (b.id, String(real.dropFirst(root.count))) }
        }
        return nil
    }

    // MARK: Loose folder

    /// `local:<hash(path)>`: the ephemeral book id of a loose folder.
    public static func folderBookID(_ url: URL) -> String {
        let real = url.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(real.utf8))
        return "local:" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Hidden directories (`.git`, `.obsidian`) stay out of a loose tree.
    public static func skipsDirectory(_ name: String) -> Bool { name.hasPrefix(".") }

    // MARK: Text coding (bytes outside the edit survive)

    /// What decoding found, so saving writes the same bytes back.
    public struct Format: Equatable, Sendable {
        public var bom: Bool
        public var crlf: Bool
        public init(bom: Bool, crlf: Bool) { self.bom = bom; self.crlf = crlf }
    }

    public static func decode(_ data: Data) -> (text: String, format: Format)? {
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF])
        guard let s = String(data: bom ? data.dropFirst(3) : data, encoding: .utf8) else { return nil }
        let crlf = s.contains("\r\n")
        return (crlf ? s.replacingOccurrences(of: "\r\n", with: "\n") : s, Format(bom: bom, crlf: crlf))
    }

    public static func encode(_ text: String, format: Format) -> Data {
        var s = text
        if format.crlf { s = s.replacingOccurrences(of: "\n", with: "\r\n") }
        var d = Data()
        if format.bom { d.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        d.append(Data(s.utf8))
        return d
    }

    /// Debounced-save target: temp file beside it, then `rename` (atomic).
    /// Never adds `id` / `title` / timestamps: the text is written as is.
    public static func write(_ text: String, format: Format, to url: URL, fm: FileManager = .default) throws {
        let data = encode(text, format: format)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).lumi-tmp-\(UUID().uuidString.prefix(8))")
        try data.write(to: temp, options: [])
        if let attrs = try? fm.attributesOfItem(atPath: url.path), let perm = attrs[.posixPermissions] {
            try? fm.setAttributes([.posixPermissions: perm], ofItemAtPath: temp.path)
        }
        _ = try fm.replaceItemAt(url, withItemAt: temp)
    }
}
