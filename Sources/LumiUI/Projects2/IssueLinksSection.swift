import SwiftUI
import LumiKit

/// The "Vínculos" section of an issue (SPEC-PROJECTS §3.4): one chip per
/// stored link (the kind icon, the label, the `↗` marker, in the link
/// colour), an item that breaks the rules as inert text in `ink3`, and the
/// paste box (URL, `Tab` for an optional title, `Enter` saves, `Esc`
/// cancels) with a refusal as one line under it. Nothing here fetches a
/// URL: commit, PR and repo chips use lumi's own icons, any other page
/// `link.external`; a click opens only through `open`.
public struct IssueLinksSection: View {
    let items: [IssueLinkItem]
    /// The item under the keyboard (nil: the section has no keyboard).
    let cursor: Int?
    let canWrite: Bool
    @Binding var box: IssueLinkBox?
    let hintPrefix: String
    let open: (Int) -> Void
    let focus: (Int) -> Void
    let add: () -> Void
    let submit: () -> Void
    let cancel: () -> Void

    public init(items: [IssueLinkItem], cursor: Int?, canWrite: Bool, box: Binding<IssueLinkBox?>,
                hintPrefix: String, open: @escaping (Int) -> Void, focus: @escaping (Int) -> Void,
                add: @escaping () -> Void, submit: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.items = items
        self.cursor = cursor
        self.canWrite = canWrite
        self._box = box
        self.hintPrefix = hintPrefix
        self.open = open
        self.focus = focus
        self.add = add
        self.submit = submit
        self.cancel = cancel
    }

    @Environment(\.theme) private var theme
    @FocusState private var field: Field?
    enum Field: Hashable { case url, title }

    /// The accessible name of a link: "<kind name>, <label>".
    public static func accessibilityName(_ l: IssueLink) -> String {
        L("links.issue.a11y", L("links.issue.kind." + l.kind.rawValue), l.label)
    }

    /// Whether the section shows at all: with no link it never does
    /// (properties stay quiet, SPEC-PROPRIEDADES §7); the first link comes
    /// from `+ propriedade`, `a` on the grid or `link.item.add`, which open
    /// the paste box, and the box shows the section.
    public static func shows(items: Int, boxOpen: Bool) -> Bool { items > 0 || boxOpen }

    /// The keys line under the rows: only while the section has the
    /// keyboard and no box is open; never a bare hint otherwise.
    public static func keysHint(focused: Bool, boxOpen: Bool) -> String? {
        focused && !boxOpen ? L("links.issue.keys") : nil
    }

    public var body: some View {
        if Self.shows(items: items.count, boxOpen: box != nil) { section }
    }

    private var section: some View {
        let ramp = theme.ramp
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(L("links.issue.section")).font(.system(size: LumiType.xxs, weight: .medium)).foregroundStyle(ramp.ink3)
                Spacer(minLength: 4)
                if canWrite, box == nil {
                    Button(action: add) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(ramp.ink3).help(L("links.issue.add"))
                        .accessibilityLabel(L("links.issue.add"))
                        .lumiHintTarget(hintPrefix + ".links.add", action: add)
                }
            }
            .padding(.horizontal, 6).frame(height: 20)
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                row(i, it)
            }
            if let hint = Self.keysHint(focused: cursor != nil, boxOpen: box != nil) {
                Text(hint).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
                    .padding(.horizontal, 6).padding(.top, 2)
            }
            if box != nil { pasteBox }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("links.issue.section"))
    }

    private var linkInk: Color { Color(MarkdownPalette.shared(theme).link) }

    @ViewBuilder
    private func row(_ i: Int, _ it: IssueLinkItem) -> some View {
        let ramp = theme.ramp
        let on = cursor == i
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let l = it.link {
            Button { focus(i); open(i) } label: {
                HStack(spacing: 6) {
                    KindIconView(LumiIcon(rawValue: l.iconID) ?? .linkExternal, tone: "ink", size: 11, ink: linkInk)
                    Text(l.label).font(.system(size: LumiType.xs)).foregroundStyle(linkInk)
                        .lineLimit(1).truncationMode(.middle)
                    Text("↗").font(.system(size: LumiType.xxs)).foregroundStyle(linkInk.opacity(0.8))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).frame(minHeight: 22)
                .background(shape.fill(on ? ramp.accentWash : .clear))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .help(l.url)
            .accessibilityLabel(Self.accessibilityName(l))
            .accessibilityHint(L("links.issue.open_help"))
            .lumiHintTarget("\(hintPrefix).link.\(i)", action: { focus(i); open(i) })
        } else {
            // a hand-written item that breaks the rules: inert, never an href
            HStack(spacing: 6) {
                Image(systemName: "link").font(.system(size: 10)).foregroundStyle(ramp.ink3)
                Text(it.raw).font(.system(size: LumiType.xs, design: .monospaced)).foregroundStyle(ramp.ink3)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(minHeight: 22)
            .background(shape.fill(on ? ramp.accentWash : .clear))
            .contentShape(shape)
            .onTapGesture { focus(i) }
            .help(L("links.issue.invalid_item"))
            .accessibilityLabel(L("links.issue.invalid_item"))
        }
    }

    private var pasteBox: some View {
        let ramp = theme.ramp
        let retitle = box?.retitle != nil
        return VStack(alignment: .leading, spacing: 4) {
            if !retitle {
                TextField(L("links.issue.url_placeholder"), text: Binding(get: { box?.url ?? "" }, set: { box?.url = $0; box?.error = nil }))
                    .textFieldStyle(.plain).font(.system(size: LumiType.xs, design: .monospaced))
                    .focused($field, equals: .url)
                    .onSubmit(submit)
                    .onKeyPress(.tab) { field = .title; box?.titleFocused = true; return .handled }
            } else if let u = box?.url {
                Text(u).font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3).lineLimit(1).truncationMode(.middle)
            }
            TextField(L("links.issue.title_placeholder"), text: Binding(get: { box?.title ?? "" }, set: { box?.title = $0; box?.error = nil }))
                .textFieldStyle(.plain).font(.system(size: LumiType.xs))
                .focused($field, equals: .title)
                .onSubmit(submit)
                .onKeyPress(.tab) {
                    guard !retitle else { return .handled }
                    field = .url
                    box?.titleFocused = false
                    return .handled
                }
            if let e = box?.error {
                Text(e.message).font(.system(size: LumiType.xxs)).foregroundStyle(theme.toneText("warning"))
                    .accessibilityAddTraits(.isStaticText)
            } else {
                Text(L("links.issue.box_hint")).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ramp.surface2))
        .lumiOnExit(perform: cancel)
        .onAppear { field = box?.titleFocused == true ? .title : .url }
    }
}
