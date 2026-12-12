import SwiftUI
import LumiKit

// The properties line (SPEC-QUADRO-VIVO §11.1): one quiet line under the
// title, the small size in ink3, items separated by ` · ` at 55 %. Items
// come from `NoteLine.compose`; the line measures them once per width and
// `NoteLine.fit` decides what leaves for "+N". Hover brightens it to ink2;
// a click on an item opens the grid on that row, elsewhere the grid.
// Shared by the issue panel and the whole note.

public struct PropLineView: View {
    let line: NoteLine.Line
    let today: String
    /// A status id → its name and stage tone.
    let status: (String) -> (name: String, tone: String)
    /// The note's set properties (key, label), for the "+N" tooltip.
    var labels: [(key: String, label: String)] = []
    var focused = false
    var hintID: String?
    /// Open the grid (on that key's row, nil: the grid).
    let open: (String?) -> Void

    public init(line: NoteLine.Line, today: String, status: @escaping (String) -> (name: String, tone: String),
                labels: [(key: String, label: String)] = [], focused: Bool = false, hintID: String? = nil,
                open: @escaping (String?) -> Void) {
        self.line = line
        self.today = today
        self.status = status
        self.labels = labels
        self.focused = focused
        self.hintID = hintID
        self.open = open
    }

    @Environment(\.theme) private var theme
    @State private var width: CGFloat = 10_000
    @State private var hover = false

    static let size = LumiType.xs
    static let sep = " · "

    static func measure(_ s: String) -> Double {
        Double((s as NSString).size(withAttributes: [.font: MarkdownPlatformFont.systemFont(ofSize: size)]).width.rounded(.up))
    }

    /// The drawn extras beside an item's text: the status dot, the bar.
    static func extra(_ it: NoteLine.Item) -> Double {
        switch it.kind {
        case .status: return 12
        case .progress: return Double(segments(it.total)) * 8 + 4
        default: return 0
        }
    }

    static func segments(_ total: Int) -> Int { min(5, max(3, total)) }

    public var body: some View {
        let texts = line.items.map { NoteLine.text($0, status: { status($0).name }, today: today) }
        let fit = NoteLine.fit(zip(line.items, texts).map { NoteLine.FitItem(w: Self.measure($1) + Self.extra($0), drop: $0.drop, prop: $0.prop) },
                               sep: Self.measure(Self.sep), budget: Double(width) - 12, more: line.more,
                               moreWidth: { Self.measure("+\($0)") })
        let ramp = theme.ramp
        let row = HStack(spacing: 0) {
            ForEach(Array(fit.kept.enumerated()), id: \.offset) { n, i in
                if n > 0 { separator }
                item(line.items[i], texts[i]).onTapGesture { open(line.items[i].prop ? line.items[i].key : nil) }
            }
            if fit.more > 0 {
                if !fit.kept.isEmpty { separator }
                Text("+\(fit.more)").help(L("note.line.more_help", hiddenLabels(fit).joined(separator: ", ")))
            }
            if fit.clipped { Text("…") }
            Spacer(minLength: 0)
        }
        .font(.system(size: Self.size).monospacedDigit())
        .foregroundStyle(hover || focused ? ramp.ink2 : ramp.ink3)
        .lineLimit(1)
        .frame(height: 20)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(focused ? ramp.accentWash : .clear))
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
        .onTapGesture { open(nil) }
        .onHover { hover = $0 }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .help(L("note.line.open"))
        if let hintID { row.lumiHintTarget(hintID, action: { open(nil) }) } else { row }
    }

    private var separator: some View {
        Text(Self.sep).foregroundStyle(theme.ramp.ink3.opacity(0.55))
    }

    private func hiddenLabels(_ fit: NoteLine.Fitted) -> [String] {
        let shown = Set(fit.kept.map { line.items[$0].key }).union(["status", "type", "title"])
        return labels.filter { !shown.contains($0.key) }.map(\.label)
    }

    @ViewBuilder
    private func item(_ it: NoteLine.Item, _ text: String) -> some View {
        switch it.kind {
        case .status:
            let tone = theme.toneIcon(status(it.value).tone)
            HStack(spacing: 5) {
                Circle().fill(tone).frame(width: 7, height: 7)
                Text(text)
            }
            .foregroundStyle(tone)
        case .priority:
            Text(text).foregroundStyle(theme.toneIcon(it.tone))
        case .date:
            Text(text).foregroundStyle(it.overdue ? theme.toneIcon("warning") : theme.ramp.ink3)
        case .late:
            Text(text).foregroundStyle(theme.toneIcon("warning"))
        case .tags:
            Text(text).foregroundStyle(theme.toneIcon("info"))
        case .progress:
            HStack(spacing: 6) {
                bar(done: it.done, total: it.total)
                Text(text)
            }
        case .assignee:
            Text(text)
        }
    }

    private func bar(done: Int, total: Int) -> some View {
        let n = Self.segments(total)
        let lit = total > 0 ? Int((Double(done) * Double(n) / Double(total)).rounded()) : 0
        return HStack(spacing: 2) {
            ForEach(0..<n, id: \.self) { i in
                Capsule().fill(i < lit ? theme.toneIcon("success") : theme.ramp.hairline).frame(width: 6, height: 4)
            }
        }
    }
}

/// The grid's read-only `Caminho` row (§11.1): the trail's stops, returns
/// marked `↺` in the warning tone. Shown when the trail has two or more stops.
public struct PropTrailRow: View {
    let stops: [(name: String, tone: String, ret: Bool)]
    public init(stops: [(name: String, tone: String, ret: Bool)]) { self.stops = stops }
    @Environment(\.theme) private var theme

    public var body: some View {
        let ramp = theme.ramp
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(L("note.grid.trail")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                .frame(width: 74, alignment: .leading)
            stops.enumerated().reduce(Text("")) { acc, e in
                let (i, s) = e
                var t = acc
                if i > 0 { t = t + Text(" → ").foregroundStyle(ramp.ink3) }
                if s.ret { t = t + Text("↺ ").foregroundStyle(theme.toneIcon("warning")) }
                return t + Text(s.name).foregroundStyle(theme.toneIcon(s.tone))
            }
            .font(.system(size: LumiType.xs))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6).frame(minHeight: 28)
    }
}
