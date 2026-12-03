import Foundation

/// Task status markers in rendered and source text (LFM 1.3 §3.4,
/// SPEC-PROJECTS §2): `[ ]`, `[x]`, `[/]`, `[-]`, `[x!]`, `[ ?]`…
public enum TaskStatusText {
    /// A marker's status character and modifier ("" when none).
    public struct Marker: Equatable, Sendable {
        public var symbol: String
        public var modifier: String
        public init(symbol: String, modifier: String = "") {
            self.symbol = symbol
            self.modifier = modifier
        }

        /// `[x!]`
        public var text: String { "[" + symbol + modifier + "]" }
        /// Plain GFM (`[ ]`, `[x]`, `[X]` without a modifier).
        public var isPlain: Bool { modifier.isEmpty && (symbol == " " || symbol == "x" || symbol == "X") }
    }

    /// The marker at the start of `s` (followed by a space, a tab or the
    /// end), or nil.
    public static func marker(atStartOf s: String) -> Marker? {
        guard s.hasPrefix("[") else { return nil }
        let g = GS(String(s.prefix(6)))
        guard let cb = Ops.parseCheckbox(g, 0) else { return nil }
        return Marker(symbol: cb.symbol.str, modifier: cb.modifier.str)
    }

    /// Split a list item's first paragraph into its marker and the rest
    /// (the marker and one following space or tab removed). Nil when the
    /// paragraph does not start with a marker.
    static func stripMarker(_ block: MarkdownBlock?) -> (Marker, MarkdownBlock)? {
        guard case let .paragraph(inline)? = block else { return nil }
        var lead = ""
        for node in inline {
            guard case let .text(t) = node else { break }
            lead += t
            if lead.count >= 6 { break }
        }
        guard let m = marker(atStartOf: lead) else { return nil }
        var drop = m.text.count
        let after = lead.dropFirst(drop).first
        if after == " " || after == "\t" { drop += 1 }
        var out: [InlineNode] = []
        for node in inline {
            if drop > 0, case let .text(t) = node {
                if t.count <= drop {
                    drop -= t.count
                    continue
                }
                out.append(.text(String(t.dropFirst(drop))))
                drop = 0
                continue
            }
            out.append(node)
        }
        return (m, .paragraph(inline: out))
    }
}
