import Foundation
import Testing
@testable import LumiKit

/// Files of other tools written to hurt (docs/SPEC-THEMES.md §10): each is
/// under 1 MiB, and is refused or read within a time limit.
@Suite("Theme import: hostile files", .serialized)
struct ThemeImportHostileTests {
    private static let limit = Duration.seconds(5)

    private func read(_ text: String, _ name: String = "x.yml") -> (format: ThemeImport.Format?, error: String?, time: Duration) {
        #expect(text.utf8.count <= ThemeImport.maxBytes)
        let start = ContinuousClock.now
        let r = ThemeImport.read(Data(text.utf8), filename: name)
        return (r.format, r.error?.code, ContinuousClock.now - start)
    }

    private static let long = String(repeating: "a", count: 500_000)

    private static let alacritty = "[colors.primary]\nbackground = \"#101418\"\nforeground = \"#e8ecf0\"\n"
    private static let alacrittyYAML = "colors:\n  primary:\n    background: \"#101418\"\n    foreground: \"#e8ecf0\"\n"

    @Test("YAML: one key of 500 KB over 65,000 children is refused, not multiplied")
    func longKeyYAML() {
        let children = (0..<65_000).map { " k\($0 % 10):" }.joined(separator: " 1\n") // 5 bytes each and up
        let r = read(Self.alacrittyYAML + Self.long + ":\n" + children + " 1\n")
        #expect(r.format == .alacritty && r.error == "import_invalid" && r.time < Self.limit, "\(r)")
    }

    @Test("TOML: the same, as a table, a dotted key, a quoted key and an inline table")
    func longKeyTOML() {
        let children = (0..<50_000).map { "k\($0) = 1\n" }.joined()
        for text in ["[\(Self.long)]\n" + children, "[\"\(Self.long)\"]\n" + children, "a.\(Self.long) = \"1\"\n" + children,
                     "\(Self.long) = { " + children.replacingOccurrences(of: "\n", with: ", ") + "}\n"] {
            let r = read(Self.alacritty + String(text.prefix(1_040_000)))
            #expect(r.format == .alacritty && r.error == "import_invalid" && r.time < Self.limit, "\(r)")
        }
    }

    @Test("a path of 256 bytes is read, one of 257 is refused")
    func pathLimit() {
        for (n, error) in [(256, nil), (257, "import_invalid")] as [(Int, String?)] {
            let key = String(repeating: "k", count: n)
            #expect(read(Self.alacritty + "[x]\n" + String(key.dropLast(2)) + " = \"1\"\n").error == error, "\(n)")
            #expect(read(key + ": 1\n" + Self.alacrittyYAML).error == error, "\(n)")
            #expect(read("x:\n  " + String(key.dropLast(2)) + ": 1\n" + Self.alacrittyYAML).error == error, "\(n)")
        }
    }

    @Test("only the values a theme needs are kept")
    func onlyWanted() throws {
        let toml = try ThemeImport.TOML.read("shell = \"x\"\n[window]\ntitle = \"y\"\n" + Self.alacritty)
        #expect(toml == ["colors.primary.background": "#101418", "colors.primary.foreground": "#e8ecf0"])
        let yaml = try ThemeImport.nested("scheme: S\nslug: s\nauthor: A\npalette:\n  base00: \"101418\"\n  other: 1\nbase01: \"181c20\"\n")
        #expect(yaml == ["scheme": "S", "author": "A", "palette.base00": "101418", "base01": "181c20"])
    }

    @Test("a repeated key refuses the file only when lumi reads it; a list's mark does not count in the size")
    func repeated() {
        #expect(read(Self.alacritty + "background = \"#000000\"\n").error == "import_invalid")
        #expect(read(Self.alacrittyYAML + "    background: \"#000000\"\n").error == "import_invalid")
        #expect(read(Self.alacrittyYAML + "x: 1\nx: 2\n").error == nil)
        let key = String(repeating: "k", count: 254)
        #expect(read(Self.alacritty + "[[x]]\n\(key) = \"1\"\n[[x]]\n\(key) = \"2\"\n").error == nil)
        #expect(read(Self.alacritty + "[[x]]\nk\(key) = \"1\"\n").error == "import_invalid")
    }

    private static let plist = "<plist version=\"1.0\"><dict>"
        + ["Background Color", "Foreground Color"].enumerated().map { i, k in
            "<key>\(k)</key><dict>" + ["Red", "Green", "Blue"].map { "<key>\($0) Component</key><real>\(i)</real>" }.joined() + "</dict>"
        }.joined() + "</dict></plist>"

    @Test("a DOCTYPE is followed to its end once, whatever the file repeats")
    func doctypeTime() {
        for piece in ["<!DOCTYPE ", "<!DOCTYPE\"", "<!doctype '", "<!", "<!-- <!DOCTYPE x>"] {
            let r = read("<?xml version=\"1.0\"?>" + String(repeating: piece, count: 1_000_000 / piece.utf8.count) + Self.plist, "x.itermcolors")
            #expect(r.error == "import_invalid" && r.time < Self.limit, "\(piece): \(r)")
        }
        // A key of a megabyte is not carried whole into every colour.
        let key = "<plist><dict><key>" + Self.long + "</key><dict>" + String(repeating: "<key>a</key><real>1</real>", count: 19_000) + "</dict></dict></plist>"
        #expect(read(key, "x.itermcolors").time < Self.limit)
    }

    @Test("the DOCTYPE's quotes hide neither its end nor an inner DTD; another encoding is refused")
    func doctype() {
        let apple = "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        for good in [xml + apple, apple, xml, "<?xml version='1.0' encoding = 'utf-8' ?>\n<!DOCTYPE plist>", "<?xml version=\"1.0\"?>",
                     "<!DOCTYPE plist SYSTEM \"a[b>c\">", "<!doctype plist PUBLIC 'a > b [c]'>"] {
            #expect(read(good + Self.plist, "x.itermcolors").error == nil, "\(good)")
        }
        for bad in ["<!DOCTYPE plist SYSTEM \">\" [<!ELEMENT a ANY>]>", "<!DOCTYPE plist SYSTEM '>' [ ]>", "<!DOCTYPE plist [ ]>", "<!DOCTYPE plist SYSTEM \"x>",
                    "<!-- <!DOCTYPE x> --><!DOCTYPE plist [ ]>", apple + apple, "<!DOCTYPE plist SYSTEM \"x\" [<!ENTITY a \"b\">]>",
                    "<!DOC<!DOCTYPE x>TYPE plist [<!ELEMENT a ANY>]>", "<?xml version=\"1.0\" encoding=\"UTF-7\"?>", "<?xml version=\"1.0\" encoding='utf-16'?>", "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>",
                    "<?xml version=\"encoding='utf-8'\" encoding=\"utf-7\"?>", "<?xml version=\"1.0\"" + String(repeating: " ", count: 300) + "encoding=\"utf-7\"?>"] {
            #expect(read(bad + Self.plist, "x.itermcolors").error == "import_invalid", "\(bad)")
        }
    }
}
