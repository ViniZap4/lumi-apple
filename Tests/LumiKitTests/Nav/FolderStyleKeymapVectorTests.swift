import Foundation
import Testing
@testable import LumiKit

/// The folder style keys of `spec/vectors/keymap/keymap.cases.json`
/// (SPEC-CORES-TIPOS §7.5, SPEC-KEYMAP A6): explorer `s` on a folder →
/// `folder.style`, and the `folderstyle` context run against
/// `FolderStylePick`.
@Suite("Folder style: keymap vectors", .enabled(if: SettingsSpecDir.url != nil))
struct FolderStyleKeymapVectorTests {
    static func key(_ k: String) -> String {
        switch k {
        case "<CR>": return "enter"
        case "<Esc>": return "esc"
        case "<Left>": return "left"
        case "<Right>": return "right"
        case "<Up>": return "up"
        case "<Down>": return "down"
        default: return k
        }
    }

    /// The Mac's id for a shell action of the explorer.
    static func commandID(_ a: ShellAction?) -> String? {
        a == .folderStyle ? "folder.style" : nil
    }

    @Test("explorer s and the folderstyle context resolve to their commands")
    func cases() throws {
        let doc = try SettingsSpecDir.json("vectors/keymap/keymap.cases.json")
        let all = try #require(doc.mapValue?["cases"]?.listValue)
        let cases = all.compactMap(\.mapValue).filter { m in
            let ctx = m["context"]?.stringValue
            let cmd = m["expect"]?.mapValue?["command"]?.stringValue ?? ""
            return ctx == "folderstyle" || (ctx == "explorer" && cmd.hasPrefix("folder.style"))
        }
        #expect(cases.count >= 9)
        for m in cases {
            let id = m["id"]?.stringValue ?? "?"
            if let only = m["clients"]?.listValue?.compactMap(\.stringValue), !only.isEmpty, !only.contains("apple") { continue }
            let keys = (m["keys"]?.listValue ?? []).compactMap(\.stringValue)
            let want = m["expect"]?.mapValue?["command"]?.stringValue
            if m["context"]?.stringValue == "explorer" {
                var km = ShellKeymap()
                var got: ShellAction?
                for k in keys { got = km.feed(KeyStroke(k), context: .explorer, now: 0) }
                #expect(Self.commandID(got) == want, "\(id)")
            } else {
                let k = try #require(keys.first.map(Self.key), "\(id)")
                #expect(FolderStylePick.command(for: k) == want, "\(id)")
                var pick = FolderStylePick(path: "P", folders: [.init(path: "P", tone: "info")])
                _ = pick.key("l")   // a change, so Enter applies
                #expect(pick.key(k) != .ignored, "\(id)")
            }
        }
    }
}
