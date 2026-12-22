import SwiftUI
import LumiKit

/// "Textos não enviados": one list for every book and account of this
/// device, with what to do about each text (SPEC-QUADRO-VIVO §10.2).
public struct UnsentListView: View {
    @Bindable var model: UnsentListModel
    @Environment(\.theme) private var theme

    public init(model: UnsentListModel) { self.model = model }

    public var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("sync.list.title")).font(LumiType.ui(LumiType.lg, .semibold)).foregroundStyle(ramp.ink1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: model.actions.close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(ramp.ink3) }
                    .buttonStyle(.plain).help(L("sync.list.close")).accessibilityLabel(L("sync.list.close"))
            }
            .padding(.horizontal, LumiSpace.sp4).padding(.vertical, LumiSpace.sp3)
            if model.list.isEmpty {
                Text(L("sync.list.empty")).font(LumiType.ui(LumiType.sm)).foregroundStyle(ramp.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.list.entries) { e in row(e.id) { entry(e) } }
                            ForEach(model.list.hidden) { h in row(h.id) { hidden(h) } }
                        }
                        .padding(.horizontal, LumiSpace.sp2).padding(.bottom, LumiSpace.sp4)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: model.selection) { _, id in if let id { scroll.scrollTo(id) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.background)
    }

    private func row(_ id: String, @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(.horizontal, LumiSpace.sp3).padding(.vertical, LumiSpace.sp2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(model.selection == id ? theme.ramp.surface2 : .clear))
            .contentShape(Rectangle())
            .onTapGesture { model.selection = id }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(model.selection == id ? .isSelected : [])
            .id(id)
    }

    @ViewBuilder
    private func entry(_ e: UnsentEntry) -> some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(place(e)).foregroundStyle(ramp.ink1).lineLimit(1).truncationMode(.middle)
                if let b = e.bookName { Text("· " + b).foregroundStyle(ramp.ink3).lineLimit(1) }
                Spacer(minLength: 8)
                status(e)
            }
            .font(LumiType.ui(LumiType.xs))
            if let t = text(e) {
                Text(t).font(LumiType.ui(LumiType.sm)).foregroundStyle(ramp.ink2).lineLimit(model.selection == e.id ? 12 : 2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let why = reason(e) {
                Text(why).font(LumiType.ui(LumiType.xs)).foregroundStyle(ramp.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if model.confirming == e.id {
                confirm(L("sync.list.confirm"))
            } else {
                HStack(spacing: 14) {
                    if case let .op(op) = e.item { button(L("note.sheet.retry"), e.id, "retry") { model.actions.retry(op) } }
                    if case let .copy(c) = e.item { button(L("sync.recovery.export"), e.id, "export") { model.actions.export(c) } }
                    if e.canOpen { button(L("sync.list.open"), e.id, "open") { model.actions.open(e) } }
                    if e.canDiscard { button(L("note.sheet.discard"), e.id, "discard") { model.askDiscard(e.id) } }
                }
                .padding(.top, 1)
            }
        }
    }

    @ViewBuilder
    private func hidden(_ h: UnsentList.Hidden) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("sync.list.hidden", h.count, h.account.description)).font(LumiType.ui(LumiType.sm)).foregroundStyle(theme.ramp.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if model.confirming == h.id {
                confirm(L("sync.list.confirm_account", h.account.description))
            } else {
                button(L("note.sheet.discard"), h.id, "discard") { model.askDiscard(h.id) }
            }
        }
    }

    private func confirm(_ question: String) -> some View {
        HStack(spacing: 14) {
            Text(question).font(LumiType.ui(LumiType.xs)).foregroundStyle(theme.toneText("danger"))
            button(L("note.sheet.discard"), "confirm", "yes", tone: "danger") { model.confirmDiscard(true) }
            button(L("books.common.cancel"), "confirm", "no") { model.confirmDiscard(false) }
        }
        .padding(.top, 1)
    }

    private func place(_ e: UnsentEntry) -> String {
        switch e.item {
        case let .op(op): op.kind == .issue ? L("sync.list.issue") : L("sync.recovery.comment_in", stem(op.path))
        case let .copy(c): c.title
        case let .note(_, title): title
        }
    }

    private func stem(_ p: String?) -> String { (((p ?? "") as NSString).lastPathComponent as NSString).deletingPathExtension }

    private func text(_ e: UnsentEntry) -> String? {
        switch e.item {
        case let .op(op): op.text
        case let .copy(c): c.text
        case .note: nil
        }
    }

    private func reason(_ e: UnsentEntry) -> String? {
        switch e.item {
        case let .op(op): op.refused ?? op.trouble.map { L("sync.list.last_try", $0.reason) }
        case let .copy(c): c.refused
        case .note: L("sync.list.note_waits")
        }
    }

    @ViewBuilder
    private func status(_ e: UnsentEntry) -> some View {
        switch e.item {
        case let .op(op) where op.refused != nil: Text(L("note.sheet.refused")).foregroundStyle(theme.toneText("warning"))
        case _ where isWaiting(e): Text(L("note.sheet.waiting")).foregroundStyle(theme.ramp.ink3)
        default: Text(L("sync.list.copy")).foregroundStyle(theme.toneText("warning"))
        }
    }

    /// A copy the server can still take goes on its own.
    private func isWaiting(_ e: UnsentEntry) -> Bool {
        if case let .copy(c) = e.item { c.uploadable && c.refused == nil } else { true }
    }

    private func button(_ title: String, _ id: String, _ what: String, tone: String = "accent", _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(.plain)
            .font(LumiType.ui(LumiType.xs, .medium)).foregroundStyle(theme.toneText(tone))
            .lumiHintTarget("unsent.\(id).\(what)", action: run)
    }
}
