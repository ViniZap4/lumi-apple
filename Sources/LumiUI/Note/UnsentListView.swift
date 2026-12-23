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
                Text(L("sync.list.empty")).font(LumiType.ui(LumiType.sm)).foregroundStyle(ramp.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(model.list.entries) { e in row(e.id) { entry(e) } }
                            ForEach(model.list.hidden) { h in row(h.id) { hidden(h) } }
                            if model.list.otherDrafts > 0 {
                                Text(L("sync.list.other_drafts", model.list.otherDrafts)).font(LumiType.ui(LumiType.sm)).foregroundStyle(ramp.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, LumiSpace.sp3).padding(.vertical, LumiSpace.sp2)
                            }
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
                if let b = e.bookName { Text("· " + b).foregroundStyle(ink(ramp.ink2, e.id)).lineLimit(1) }
                Spacer(minLength: 8)
                status(e)
            }
            .font(LumiType.ui(LumiType.xs))
            if let t = text(e) {
                Text(t).font(LumiType.ui(LumiType.sm)).foregroundStyle(ink(ramp.ink2, e.id)).lineLimit(model.selection == e.id ? 12 : 2)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let why = reason(e) {
                Text(why).font(LumiType.ui(LumiType.xs)).foregroundStyle(ink(ramp.ink2, e.id)).fixedSize(horizontal: false, vertical: true)
            }
            if model.confirming == e.id, model.sending {
                confirm(L(e.losesProperties ? "sync.list.confirm_new_text" : "sync.list.confirm_new"), yes: L("sync.list.send_new"), tone: "accent")
            } else if model.confirming == e.id {
                confirm(L("sync.list.confirm"))
            } else {
                HStack(spacing: 14) {
                    if case let .op(op) = e.item { button(L("note.sheet.retry"), e.id, "retry") { model.actions.retry(op) } }
                    if case let .copy(c) = e.item { button(L("sync.list.export_documents"), e.id, "export") { model.actions.export(c) } }
                    if e.isLacking { button(L("sync.list.send_new"), e.id, "send_new") { model.askSendNew(e.id) } }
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
            Text(L("sync.list.hidden", h.count, h.account.description)).font(LumiType.ui(LumiType.sm)).foregroundStyle(ink(theme.ramp.ink2, h.id))
                .fixedSize(horizontal: false, vertical: true)
            if model.confirming == h.id {
                if model.exporting {
                    confirm(L("sync.list.confirm_export", h.count, h.account.description), yes: L("sync.list.key_export"), tone: "accent")
                } else {
                    confirm(L("sync.list.confirm_account", h.count, h.account.description))
                }
            } else {
                HStack(spacing: 14) {
                    button(L("sync.list.key_export"), h.id, "export") { model.askExport(h.id) }
                    button(L("note.sheet.discard"), h.id, "discard") { model.askDiscard(h.id) }
                }
            }
        }
    }

    private func confirm(_ question: String, yes: String = L("note.sheet.discard"), tone: String = "danger") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(question).font(LumiType.ui(LumiType.xs)).foregroundStyle(tone == "danger" ? theme.onSelectedRow(theme.toneText(tone)) : theme.ramp.ink1)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                button(yes + " (y)", "confirm", "yes", tone: tone) { model.confirm(true) }
                button(L("books.common.cancel") + " (n)", "confirm", "no") { model.confirm(false) }
            }
        }
        .padding(.top, 1)
    }

    private func place(_ e: UnsentEntry) -> String {
        switch e.item {
        case let .op(op): op.kind == .issue ? L("sync.list.issue") : L("sync.recovery.comment_in", stem(op.path))
        case let .copy(c): c.title
        case let .note(_, title): title
        case .draft: L("sync.recovery.comment_in", stem(e.path))
        case let .unread(u): u.displayTitle
        }
    }

    private func stem(_ p: String?) -> String { (((p ?? "") as NSString).lastPathComponent as NSString).deletingPathExtension }

    private func text(_ e: UnsentEntry) -> String? {
        switch e.item {
        case let .op(op): op.text
        case let .copy(c): c.text
        case let .draft(d, _): d.state.draft
        case .note, .unread: nil
        }
    }

    /// The refusal, and that it may be on the server all the same.
    private func copyReason(_ c: RecoveredNote) -> String? {
        let there = L("sync.recovery.may_have_arrived")
        guard c.mayBeThere, c.refused != there else { return c.refused }
        return [c.refused, there].compactMap { $0 }.joined(separator: " ")
    }

    private func reason(_ e: UnsentEntry) -> String? {
        switch e.item {
        case let .op(op): op.refused ?? op.trouble.map { $0.disk == true ? $0.reason : L("sync.list.last_try", $0.reason) }
        case let .copy(c): copyReason(c)
        case .draft: nil
        case .unread: L("sync.list.unread_why")
        case .note where e.isLacking: L("sync.list.note_lacking")
        case .note: e.bookID == nil ? L("sync.list.note_no_book") : L("sync.list.note_waits")
        }
    }

    /// `c` where it is drawn: the selected row has a fill of its own.
    private func ink(_ c: Color, _ id: String?) -> Color { id != nil && model.selection == id ? theme.onSelectedRow(c) : c }

    @ViewBuilder
    private func status(_ e: UnsentEntry) -> some View {
        switch e.item {
        case let .op(op) where op.refused != nil: Text(L("note.sheet.refused")).foregroundStyle(ink(theme.toneText("warning"), e.id))
        case .unread: Text(L("sync.list.unread")).foregroundStyle(ink(theme.toneText("warning"), e.id))
        case .draft: Text(L("sync.list.draft")).foregroundStyle(ink(theme.ramp.ink2, e.id))
        case .note where e.isLacking: Text(L("sync.list.only_here")).foregroundStyle(ink(theme.toneText("warning"), e.id))
        case _ where isWaiting(e): Text(L("note.sheet.waiting")).foregroundStyle(ink(theme.ramp.ink2, e.id))
        default: Text(L("sync.list.copy")).foregroundStyle(ink(theme.toneText("warning"), e.id))
        }
    }

    /// A copy the server can still take goes on its own.
    private func isWaiting(_ e: UnsentEntry) -> Bool {
        if case let .copy(c) = e.item { c.uploadable && c.refused == nil } else { true }
    }

    private func button(_ title: String, _ id: String, _ what: String, tone: String = "accent", _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(.plain)
            .font(LumiType.ui(LumiType.xs, .medium)).foregroundStyle(ink(theme.toneText(tone), id == "confirm" ? model.selection : id))
            .lumiHintTarget("unsent.\(id).\(what)", action: run)
    }
}
