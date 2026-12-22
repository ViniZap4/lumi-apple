import SwiftUI
import LumiKit
import LumiUI

/// One palette row.
struct PaletteItem: Identifiable {
    enum Kind { case note, folder, book, command, theme }
    let id: String
    let kind: Kind
    let title: String
    var subtitle: String = ""
    var shortcut: String = ""
    /// Extra words the fuzzy matcher sees (`:book`, `q`, …).
    var aliases: String = ""
    /// Kind glyph of a note (board / canvas).
    var symbol: String?
    /// The kind tone of `symbol` (SPEC-CORES-TIPOS §6); nil = untoned.
    var tone: String?
    /// A theme's miniature, in place of the icon.
    var swatch: ThemeInfo?
    /// The heading this row sits under (the theme list).
    var section: String?
    let run: @MainActor () -> Void

    var icon: String {
        if let symbol { return symbol }
        switch kind {
        case .note: return "doc.text"
        case .folder: return "folder"
        case .book: return "books.vertical"
        case .command: return "chevron.right"
        case .theme: return "paintpalette"
        }
    }

    var matchKey: String { [title, subtitle, aliases].joined(separator: " ") }
}

/// ⌘K / `space` (`space ;` = command mode) — open notes, switch books and run every command
/// that used to live in the toolbar.
struct CommandPalette: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Namespace private var slab
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        let items = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(appState.paletteCommandMode ? ":" : "›")
                    .font(ShellFont.palette)
                    .foregroundStyle(theme.toneText("accent"))
                TextField("", text: $query, prompt: Text(appState.paletteThemes ? L("settings.theme.filter") : appState.paletteCommandMode ? L("palette.prompt.command") : L("palette.prompt.open"))
                    .foregroundStyle(theme.textDim.opacity(0.8)))
                    .textFieldStyle(.plain)
                    .font(ShellFont.palette)
                    .foregroundStyle(theme.text)
                    .focused($focused)
                    // `Space ;`: a leading `;` turns the palette into lumi's
                    // command line (`:` is vim only, owner 2026-12-01).
                    .onChange(of: query) { _, q in
                        if appState.paletteThemes { return }
                        if !appState.paletteCommandMode, q == ";" {
                            query = ""
                            appState.paletteCommandMode = true
                        } else if !appState.paletteCommandMode, appState.focusedP2Model?.leader(q) == true {
                            // the project view's own leader chords (the
                            // panel's `Space v p`, `Space t c`, §3.1)
                            close()
                        } else if !appState.paletteCommandMode, let c = LeaderCommand.forPaletteQuery(q, projectsModel: appState.projectsModel),
                                  appState.openBook != nil || !c.needsBook, !c.needsCreate || appState.can("note.create") {
                            // `Space n k` and the rest of the leader tree
                            // (SPEC-KEYMAP §3.1): the whole fresh query.
                            close()
                            DispatchQueue.main.async { appState.runLeader(c) }
                        }
                    }
                    .onSubmit { run(items) }
                    .onKeyPress(.escape) { close(); return .handled }
                    .onKeyPress(.downArrow) { move(1, items.count); return .handled }
                    .onKeyPress(.upArrow) { move(-1, items.count); return .handled }
                    .onKeyPress(keys: ["n", "j"]) { press in
                        guard press.modifiers.contains(.control) else { return .ignored }
                        move(1, items.count); return .handled
                    }
                    .onKeyPress(keys: ["p", "k"]) { press in
                        guard press.modifiers.contains(.control) else { return .ignored }
                        move(-1, items.count); return .handled
                    }
            }
            .padding(.horizontal, 18)
            .frame(height: 52)
            Hairline()
            if items.isEmpty {
                Text(L("palette.no_match"))
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.textDim)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                if let s = item.section, i == 0 || items[i - 1].section != s {
                                    Text(s)
                                        .font(ShellFont.small)
                                        .foregroundStyle(theme.textDim)
                                        .padding(.horizontal, 12)
                                        .padding(.top, i == 0 ? 6 : 12)
                                        .padding(.bottom, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                row(item, selected: i == selection)
                                    .id(item.id)
                                    // Results ripple in (and again per query).
                                    .staggerIn(i, active: appState.motionEnabled)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selection = i
                                        run(items)
                                    }
                            }
                        }
                        .padding(6)
                        .environment(\.lumiSlab, slab)
                        .animation(appState.animation(.travel), value: selection)
                    }
                    .frame(maxHeight: 400)
                    .onChange(of: selection, initial: appState.paletteThemes) { _, s in
                        if s < items.count { proxy.scrollTo(items[s].id) }
                    }
                }
            }
        }
        .frame(width: 640)
        .lumiGlass(theme: theme, radius: LumiRadius.xl)
        .onAppear {
            query = appState.paletteSeed
            appState.paletteSeed = ""
            focused = true
        }
        .onAppear {
            // The theme list opens on the theme in use.
            if appState.paletteThemes, let i = results.firstIndex(where: { $0.id == "t:" + appState.theme.id }) { selection = i }
        }
        .onChange(of: query) { _, _ in selection = 0 }
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            if let t = item.swatch {
                ThemeSwatch(t)
            } else {
                Image(systemName: item.icon)
                    .font(.system(size: 11, weight: item.tone.map { KindStyle.split($0).strong } == true ? .bold : .regular))
                    .foregroundStyle(item.tone.flatMap { $0 == "ink" ? nil : theme.toneIcon($0) } ?? (selected ? theme.accent : theme.textDim))
                    .frame(width: 16)
            }
            Text(item.title)
                .font(ShellFont.row)
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(ShellFont.small)
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !item.shortcut.isEmpty { KeyCap(item.shortcut) }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background {
            // The selection slab glides between results.
            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.primary.opacity(theme.isDark ? 0.18 : 0.12))
                    .matchedGeometryEffect(id: "palette-slab", in: slab)
            }
        }
    }

    private func move(_ d: Int, _ n: Int) {
        guard n > 0 else { return }
        selection = ((selection + d) % n + n) % n
    }

    private func close() {
        appState.showPalette = false
    }

    private func run(_ items: [PaletteItem]) {
        guard selection < items.count else { return }
        let item = items[selection]
        close()
        DispatchQueue.main.async { item.run() }
    }

    // MARK: Items

    private var results: [PaletteItem] {
        var q = query.trimmingCharacters(in: .whitespaces)
        if appState.paletteThemes { return themeResults(q) }
        if q.hasPrefix(":") { q.removeFirst() }
        let commands = commandItems
        let books = bookItems
        if q.isEmpty {
            return appState.paletteCommandMode ? commands : commands + books
        }
        let themes = themeItems
        let notes = noteItems + folderItems
        let pool = appState.paletteCommandMode ? commands + books + themes + notes : notes + books + commands + themes
        return Array(FuzzyMatch.rank(pool, query: q, key: \.matchKey).prefix(80))
    }

    private var noteItems: [PaletteItem] {
        let all = appState.explorer.tree.allNotes
        let kinds = all.map { appState.entryKind($0) }
        let names = NoteKind.disambiguated(zip(all, kinds).map { (title: $0.name, kind: $1) })
        return zip(all, zip(kinds, names)).map { entry, kn in
            let style = appState.entryStyle(entry)
            return PaletteItem(id: "n:" + entry.key, kind: .note, title: kn.1,
                        subtitle: NoteTree.dirOf(entry.path), aliases: kn.0.suffix,
                        symbol: style.icon.symbolName, tone: style.tone) {
                appState.explorer.nav.reveal(noteID: entry.note?.id ?? entry.path)
                if appState.isNoteOpen {
                    // Into the focused pane (⌘↩ would be a split: use :vsplit).
                    appState.openNoteIn(entry.path, where: .current, from: appState.focusedLeaf)
                } else {
                    appState.open(entry)
                }
            }
        }
    }

    /// Folders of the open book, in their style (SPEC-CORES-TIPOS §7.5):
    /// open the explorer there.
    private var folderItems: [PaletteItem] {
        appState.explorer.tree.allFolders.map { entry in
            let style = appState.entrySymbol(entry)
            let parent = NoteTree.dirOf(entry.path)
            return PaletteItem(id: "d:" + entry.path, kind: .folder, title: entry.name + "/",
                               subtitle: parent, aliases: "pasta folder",
                               symbol: style.symbol, tone: style.tone) {
                appState.openFloatingExplorer()
                appState.explorer.nav.goTo(entry.path)
            }
        }
    }

    private var bookItems: [PaletteItem] {
        let flat = BookSwitcherOrder.flattened(appState.books.books)
        return flat.enumerated().map { i, book in
            let host = book.serverURL.map(ServerURL.displayHost) ?? L("palette.this_device")
            return PaletteItem(id: "b:" + book.id, kind: .book, title: book.name,
                               subtitle: host, shortcut: i < 9 ? "⌃\(i + 1)" : "", aliases: "book switch",
                               symbol: (book.kind == .bound ? LumiIcon.bookBound : LumiIcon.book).symbolName) {
                Task { await appState.selectBook(book) }
            }
        }
    }

    private var themeItems: [PaletteItem] {
        let current = appState.theme.id
        let library = ThemeCenter.shared.library, all = library.themes, names = library.names
        return ThemeCatalog.grouped(all).flatMap { g in
            g.themes.map { t in
                PaletteItem(id: "t:" + t.id, kind: .theme, title: L("palette.theme_named", ThemeFiles.label(t, among: names)),
                            subtitle: t.id == current ? L("palette.current") : g.family.name(),
                            aliases: "colorscheme tema theme " + t.searchText, swatch: t) {
                    appState.pickTheme(t)
                }
            }
        }
    }

    /// "Tema…": only the themes, by family; typing filters them.
    private func themeResults(_ q: String) -> [PaletteItem] {
        let current = appState.theme.id
        let library = ThemeCenter.shared.library, all = library.themes, names = library.names
        return ThemeCatalog.grouped(all.filter { $0.matches(q) }).flatMap { g in
            g.themes.map { t in
                PaletteItem(id: "t:" + t.id, kind: .theme, title: ThemeFiles.label(t, among: names), subtitle: t.id == current ? L("palette.current") : "",
                            swatch: t, section: g.family.name()) { appState.pickTheme(t) }
            }
        }
    }

    private var commandItems: [PaletteItem] {
        var out: [PaletteItem] = []
        func cmd(_ id: String, _ title: String, _ shortcut: String = "", aliases: String = "", _ run: @escaping @MainActor () -> Void) {
            out.append(PaletteItem(id: "c:" + id, kind: .command, title: title, shortcut: shortcut, aliases: aliases, run: run))
        }
        let open = appState.openBook != nil
        // Início (HOME.md): `Space g h`, `:inicio`.
        cmd("inicio", L("palette.cmd.home"), LeaderCommand.goHome.hint,
            aliases: "inicio home início começo hoje recentes livros greeting tela inicial") { appState.showInicio() }
        if open {
            if appState.can("note.create") {
                cmd("new-note", L("palette.cmd.new_note"), "a " + LeaderCommand.newNote.hint, aliases: "create add nova nota") {
                    appState.runLeader(.newNote)
                }
                cmd("new-board", L("palette.cmd.new_board"), LeaderCommand.newBoard.hint,
                    aliases: "create new board kanban obsidian lanes cards novo") { appState.runLeader(.newBoard) }
                cmd("new-from-template", L("palette.cmd.new_from_template"), LeaderCommand.newFromTemplate.hint,
                    aliases: "modelo template criar create nova nota new obsidian templates") { appState.runLeader(.newFromTemplate) }
            }
            cmd("issue.props.toggle", L("palette.cmd.issue_props"), LeaderCommand.issueProps.hint,
                aliases: "issue propriedades properties campos fields grade grid lateral") { appState.runLeader(.issueProps) }
            cmd("link.item.add", L("palette.cmd.issue_link_add"),
                aliases: "issue vincular link externo url pr pull request vínculos links external") { appState.linkAddFromPalette() }
            cmd("comment.sheet.toggle", L("palette.cmd.comments"), LeaderCommand.comments.hint,
                aliases: "comentários comments conversas conversations") { appState.runLeader(.comments) }
            if appState.focusedTemplateEditor != nil {
                cmd("insert-template", L("palette.cmd.insert_template"), LeaderCommand.insertTemplate.hint,
                    aliases: "modelo template inserir insert cursor obsidian templates") { appState.runLeader(.insertTemplate) }
                cmd("task-promote", L("palette.cmd.promote_task"), LeaderCommand.promoteTask.hint,
                    aliases: "tarefa task nota note promover promote lembrete reminder transformar") { appState.runLeader(.promoteTask) }
                cmd("task-toggle", L("palette.cmd.toggle_task"), LeaderCommand.toggleTask.hint,
                    aliases: "tarefa task toggle concluir check done marcar") { appState.runLeader(.toggleTask) }
            }
            // The Mac's AI: no entry at all while it is off (SPEC-KEYMAP §3.1).
            if appState.inAppAI.isOn {
                cmd("ai-ask", L("palette.cmd.ai_ask"), LeaderCommand.aiAsk.hint,
                    aliases: "ia ai perguntar ask chat conversa assistente claude apple intelligence") { appState.openAIPanel(note: true) }
                cmd("ai-book", L("palette.cmd.ai_book"), aliases: "ia ai livro book chat conversa") { appState.openAIPanel(note: false) }
                if appState.isNoteOpen {
                    cmd("ai-summarize", L("palette.cmd.ai_summarize"), LeaderCommand.aiSummarize.hint,
                        aliases: "ia ai resumo summary resumir") { appState.aiSummarizeNote() }
                }
                if appState.isNoteOpen {
                    cmd("ai-document", L("palette.cmd.ai_document"), LeaderCommand.aiDocument.hint,
                        aliases: "ia ai documentar documento document organizar estruturar") { appState.aiDocumentNote() }
                    cmd("ai-canvas", L("palette.cmd.ai_canvas"), LeaderCommand.aiCanvas.hint,
                        aliases: "ia ai canvas mapa mental mind map conceitos") { appState.aiCanvasFromSelection() }
                    cmd("ai-review", L("palette.cmd.ai_review"), LeaderCommand.aiReview.hint,
                        aliases: "ia ai revisar review revisão critica feedback") { appState.aiReviewNote() }
                }
                if appState.inAppAI.settings.helperTitleTags, appState.isNoteOpen {
                    cmd("ai-title-tags", L("palette.cmd.ai_title_tags"), aliases: "ia ai titulo title tags sugerir") { appState.aiSuggestTitleTags() }
                }
                if appState.inAppAI.settings.helperCardsFromText, appState.focusedTemplateEditor != nil {
                    cmd("ai-cards", L("palette.cmd.ai_cards"), LeaderCommand.aiCards.hint,
                        aliases: "ia ai cartoes cards kanban gerar") { appState.aiCardsFromSelection() }
                }
                if appState.inAppAI.settings.helperSprintSummary, appState.isNoteOpen {
                    cmd("ai-sprint", L("palette.cmd.ai_sprint"), aliases: "ia ai sprint resumo status") { appState.aiSprintSummary() }
                }
            }
            cmd("folder-style", L("folderstyle.palette"), "s",
                aliases: "estilo pasta cor ícone folder style colour color icon") { appState.folderStyleFromPalette() }
            cmd("folder-settings", L("palette.cmd.folder_settings"),
                aliases: "pastas folders regras rules modelos templates configurações livro book settings") {
                appState.openBookSettings(.folders)
            }
            cmd("agenda", L("palette.cmd.agenda"), LeaderCommand.agenda.hint,
                aliases: "agenda tarefas prazos datas due tasks atrasadas hoje próximos lembretes reminders") { appState.openDates(.agenda) }
            cmd("calendar", L("palette.cmd.calendar"), LeaderCommand.calendar.hint,
                aliases: "calendário calendar mês semana month week datas") { appState.openDates(.calendar) }
            cmd("calendar-split", L("palette.cmd.calendar_split"), aliases: "calendário calendar ao lado split :vcalendario") { appState.openDates(.calendar, split: true) }
            cmd("agenda-split", L("palette.cmd.agenda_split"), aliases: "agenda ao lado split :vagenda") { appState.openDates(.agenda, split: true) }
            cmd("calendar-books", appState.calendarBooks.on ? L("palette.cmd.calendar_this_book") : L("palette.cmd.calendar_all_books"),
                aliases: "calendário calendar todos os livros all books agenda") {
                if !appState.dates.isOpen { appState.openDates(.calendar) }
                appState.toggleCalendarBooks()
            }
            if appState.isNoteOpen, let p = appState.panePath(appState.focusedLeaf), appState.projectOfBoard(p, leaf: appState.focusedLeaf) != nil {
                cmd("convert-issues", L("palette.cmd.convert_issues"), aliases: "converter cartões issues promover card promote projeto board") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey(KanbanBoardModel.convertKey))
                }
            }
            cmd("today", L("palette.cmd.today"), LeaderCommand.today.hint,
                aliases: "hoje today daily diário nota diária journal") { appState.openDaily() }
            // The project sheet (SPEC-PROJECTS §4; SPEC-KEYMAP §6).
            cmd("project", L("palette.cmd.project"), LeaderCommand.project.hint, aliases: "projeto project scrum gestão painel :projeto") { appState.runLeader(.project) }
            cmd("project-backlog", L("palette.cmd.project_backlog"), LeaderCommand.projectBacklog.hint, aliases: "backlog projeto :backlog") { appState.runLeader(.projectBacklog) }
            cmd("project-plan", L("palette.cmd.project_plan"), LeaderCommand.projectPlan.hint, aliases: "planejar sprint planning capacidade") { appState.runLeader(.projectPlan) }
            cmd("project-sprint", L("palette.cmd.project_sprint"), LeaderCommand.projectSprint.hint, aliases: "sprint burndown fechar :sprint") { appState.runLeader(.projectSprint) }
            cmd("project-roadmap", L("palette.cmd.project_roadmap"), LeaderCommand.projectRoadmap.hint, aliases: "roadmap linha do tempo marcos épicos timeline :roadmap") { appState.runLeader(.projectRoadmap) }
            cmd("project-issues", L("palette.cmd.project_issues"), LeaderCommand.projectIssues.hint, aliases: "issues tabela tarefas :issues") { appState.runLeader(.projectIssues) }
            cmd("project-reports", L("palette.cmd.project_reports"), LeaderCommand.projectReports.hint, aliases: "relatórios relatorios velocidade burndown burn-up reports :relatorios") { appState.runLeader(.projectReports) }
            if appState.can("note.create") {
                cmd("project-new", L("palette.cmd.new_project"), LeaderCommand.newProject.hint, aliases: "novo projeto new project criar") { appState.runLeader(.newProject) }
                cmd("sprint-new", L("palette.cmd.new_sprint"), LeaderCommand.newSprint.hint, aliases: "novo sprint new sprint criar") { appState.runLeader(.newSprint) }
                cmd("milestone-new", L("palette.cmd.new_milestone"), LeaderCommand.newMilestone.hint, aliases: "novo marco milestone criar") { appState.runLeader(.newMilestone) }
                cmd("epic-new", L("palette.cmd.new_epic"), LeaderCommand.newEpic.hint, aliases: "novo épico epico epic criar") { appState.runLeader(.newEpic) }
                cmd("issue-new", L("palette.cmd.new_issue"), LeaderCommand.newIssue.hint, aliases: "nova issue new issue tarefa criar") { appState.runLeader(.newIssue) }
            }
            if appState.openNoteKind == .canvas {
                cmd("canvas-timeline", L("palette.cmd.canvas_timeline"), aliases: "timeline layout datas organizar por data") {
                    appState.canvasTimeline()
                }
            }
            if let local = appState.openBook, local.kind == .local {
                cmd("link-server", L("palette.cmd.link_server"), aliases: "ligar servidor link upload subir enviar server :ligar") {
                    appState.linkServerBook = local
                }
            }
            cmd("book-settings", L("palette.cmd.book_settings"), "⌥⌘,", aliases: "book members roles invites audit rename delete") {
                appState.showBookSettings = true
            }
            cmd("sync", L("palette.cmd.sync_now"), "R", aliases: "refresh reload") { appState.refreshBook() }
            if appState.panePath(appState.focusedLeaf) != nil {
                cmd("copy-heading-link", L("palette.cmd.copy_heading_link"), LeaderCommand.copyHeadingLink.hint,
                    aliases: "copy link heading title section anchor wikilink título seção") {
                    appState.runLeader(.copyHeadingLink)
                }
                cmd("copy-block-link", L("palette.cmd.copy_block_link"), LeaderCommand.copyBlockLink.hint,
                    aliases: "copy link block reference ^id bloco referência") {
                    appState.runLeader(.copyBlockLink)
                }
                cmd("links-convert-note", L("palette.cmd.links_convert_note"), ":links convert",
                    aliases: "convert wikilinks markdown links explicit path converter nota") {
                    appState.convertLinksInFocusedNote()
                }
            }
            cmd("links-convert-book", L("palette.cmd.links_convert_book"), ":links convert book",
                aliases: "convert wikilinks markdown links explicit path converter livro book all") {
                appState.convertLinksInBook()
            }
            cmd("hidden", appState.preferences.explorerShowHidden ? L("palette.cmd.hide_hidden") : L("palette.cmd.show_hidden"), ".", aliases: "dotfiles") {
                appState.preferences.explorerShowHidden.toggle()
                appState.explorer.setShowHidden(appState.preferences.explorerShowHidden)
            }
            cmd("preview", appState.preferences.explorerShowPreview ? L("palette.cmd.hide_preview_column") : L("palette.cmd.show_preview_column"), "zp") {
                appState.preferences.explorerShowPreview.toggle()
            }
        }
        if open {
            cmd("explorer", L("palette.cmd.explorer"), "-", aliases: "files browse navigate floating yazi :explore") {
                appState.openFloatingExplorer()
            }
        }
        if appState.isNoteOpen {
            cmd("vsplit", L("palette.cmd.vsplit"), "⌃w v", aliases: "pane window side by side") { appState.splitPane(.vertical) }
            cmd("hsplit", L("palette.cmd.hsplit"), "⌃w s", aliases: "pane window stacked below") { appState.splitPane(.horizontal) }
            if appState.isSplit {
                cmd("close-pane", L("palette.cmd.close_pane"), "⌃w q", aliases: "pane window :close") { appState.closeFocusedPane() }
                cmd("only-pane", L("palette.cmd.only_pane"), "⌃w o", aliases: "pane window :only") { appState.onlyPane() }
                cmd("equal-panes", L("palette.cmd.equal_panes"), "⌃w =", aliases: "pane window resize") { appState.performLayout(.equalize) }
                cmd("zoom-pane", appState.isZoomed ? L("palette.cmd.unzoom_pane") : L("palette.cmd.zoom_pane"), "⌃w z",
                    aliases: "pane window maximize focus tmux fullscreen :zoom") { appState.toggleZoom() }
            }
            cmd("lumi-link", L("palette.cmd.lumi_link"), aliases: "deep link url share open copy") { appState.copyLumiLink() }
            cmd("edit", appState.noteViewMode == .reading ? L("palette.cmd.edit_mode") : L("palette.cmd.read_mode"), "⌘E", aliases: "toggle reading") { appState.toggleEditing() }
            if appState.openNoteKind == .canvas {
                cmd("canvas-zoom-in", L("palette.cmd.canvas_zoom_in"), "+ = zi ⌘+", aliases: "magnify bigger") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("+"))
                }
                cmd("canvas-zoom-out", L("palette.cmd.canvas_zoom_out"), "_ zo ⌘-", aliases: "smaller") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("_"))
                }
                cmd("canvas-fit", L("palette.cmd.canvas_fit"), "0 zf", aliases: "zoom fit all reset") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("0"))
                }
            }
            if appState.openNoteKind != .markdown {
                cmd("structured-reading", appState.openNoteKind == .canvas ? L("palette.cmd.reading_canvas") : L("palette.cmd.reading_board"), "q",
                    aliases: "view mode read only navigate") { appState.setNoteViewMode(.reading) }
                cmd("structured-edit", appState.openNoteKind == .canvas ? L("palette.cmd.edit_canvas") : L("palette.cmd.edit_board"), "e",
                    aliases: "view mode interactive move drag") {
                    appState.setNoteViewMode(NoteViewMode.editView(for: appState.openNoteKind, markdown: .live))
                }
            }
            cmd("close", L("palette.cmd.close"), "q", aliases: "close quit") { appState.closeNote() }
            cmd("live", L("palette.cmd.live"), ":live", aliases: "wysiwyg render inline edit mode") { appState.setNoteViewMode(.live) }
            cmd("source", L("palette.cmd.source"), ":source", aliases: "raw markdown edit mode") { appState.setNoteViewMode(.source) }
            cmd("split-preview", appState.splitPreviewShown ? L("palette.cmd.hide_split_preview") : L("palette.cmd.show_split_preview"),
                "\\p", aliases: "preview split side by side render :preview") { appState.toggleSplitPreview() }
        }
        if appState.surface == .reader {
            cmd("hints", L("palette.cmd.hints"), "F", aliases: "hint mode vimium mouse") {
                // After the palette closes, so its rows aren't labelled.
                Task { @MainActor in appState.startHints() }
            }
        }
        cmd("switch-book", L("palette.cmd.switch_book"), "gb", aliases: "livros books switch book open accounts contas") {
            appState.openBookSwitcher()
        }
        cmd("hover", appState.preferences.hoverPreviews ? L("palette.cmd.hover_off") : L("palette.cmd.hover_on"), "K",
            aliases: "preview link card popover") {
            appState.preferences.hoverPreviews.toggle()
        }
        cmd("new-book", L("palette.cmd.new_book"), aliases: "create book vault") { appState.showNewBook = true }
        // Início's book actions (LUMI-144): books.link, accounts.open.
        cmd("link-book", L("home.books.actions.link"), aliases: "ligar link book server servidor") { appState.inicioLinkBook() }
        cmd("accounts", L("home.books.actions.accounts"), aliases: "contas accounts servers servidores") { appState.inicioAccounts() }
        cmd("link-folder", L("palette.cmd.link_folder"), aliases: "local folder open add") { appState.showLinkFolder = true }
        cmd("manage-books", L("palette.cmd.manage_books"), aliases: "books servers servidores livros :livros :books remove reorder") { appState.showManageBooks = true }
        cmd("add-server", L("palette.cmd.add_server"), aliases: "sign in login account") {
            appState.signInPrefill = nil
            appState.showAddServer = true
        }
        cmd("theme", L("palette.cmd.theme"), aliases: "colorscheme appearance") { appState.query(paletteFor: .themes) }
        cmd("theme-add", L("settings.theme.add"), aliases: "import theme file colorscheme iterm alacritty base16 vs code importar tema arquivo") {
            appState.showThemeImporter = true
        }
        cmd("settings", L("palette.cmd.settings"), "⌘,", aliases: "preferences vim escape vimrc :settings") { appState.showSettings = true }
        for e in appState.settingPaletteEntries() {
            cmd("setting:" + e.id, e.title, e.value, aliases: e.aliases) { e.run() }
        }
        cmd("legend", appState.preferences.showKeybindsBar ? L("palette.cmd.legend_hide") : L("palette.cmd.legend_show"), aliases: "view keys hints which-key") {
            appState.preferences.showKeybindsBar.toggle()
        }
        cmd("zen", appState.zen.isOn ? L("palette.cmd.zen_off") : L("palette.cmd.zen_on"), "\\z ⌃⌘Z",
            aliases: "zen focus minimal distraction free chrome hide bars traffic lights :zen") { appState.zen.toggle() }
        cmd("keys", L("palette.cmd.keys"), "?", aliases: "help keymap") { appState.showHelp = true }
        // SPEC-ENTERPRISE §11.7: palette only, no default key.
        if !appState.deviceApprovalAccounts.isEmpty {
            cmd("device-approve", L("palette.cmd.device_approve"),
                aliases: "aprovar dispositivo device approve sign in login tui terminal cli código code") {
                appState.openDeviceApproval()
            }
        }
        cmd("offline-copies", L("palette.cmd.offline_copies"), aliases: "recover conflict pending export offline unsent :pendentes") {
            appState.openUnsentList()
        }
        // Sign-out wording (SPEC-LIVROS §8.1, owner decision 2026-12-11):
        // "Sair de @user", the scope only when it goes beyond this app.
        for acc in appState.accounts.accounts where appState.accounts.state(acc.key).isSignedIn {
            cmd("signout-" + acc.key.description, L("palette.cmd.sign_out", appState.accountDisplay(acc.key)),
                aliases: "logout account " + acc.key.description) {
                appState.requestSignOut(acc.key)
            }
        }
        for acc in appState.accounts.accounts where appState.accounts.state(acc.key).isSignedIn {
            let key = acc.key
            out.append(PaletteItem(id: "c:signout-mac-" + key.description, kind: .command,
                                   title: L("palette.cmd.sign_out_mac", appState.accountDisplay(key)),
                                   subtitle: L("palette.cmd.sign_out_mac_scope"),
                                   aliases: "logout account everywhere terminal tui sair neste mac " + key.description) {
                appState.requestSignOutEverywhere(key)
            })
        }
        #if os(macOS)
        for acc in appState.accounts.accounts where !appState.accounts.state(acc.key).isSignedIn {
            cmd("link-terminal-" + acc.key.description, L("palette.cmd.link_terminal", acc.key.description),
                aliases: "sign in login account tui terminal ligar") {
                appState.linkFromTerminal(acc.key)
            }
        }
        #endif
        for acc in appState.accounts.accounts where !appState.accounts.state(acc.key).isSignedIn {
            cmd("signin-" + acc.key.description, L("palette.cmd.sign_in", acc.key.description), aliases: "login account") {
                appState.signInPrefill = acc.key
                appState.showAddServer = true
            }
        }
        for acc in appState.accounts.accounts {
            #if os(macOS)
            let removeTitle = L("palette.cmd.remove_account", appState.accountDisplay(acc.key))
            #else
            let removeTitle = L("palette.cmd.remove_account_device", appState.accountDisplay(acc.key))
            #endif
            cmd("remove-" + acc.key.description, removeTitle, aliases: "account forget delete remover conta " + acc.key.description) {
                appState.requestRemoveAccount(acc.key)
            }
        }
        return out
    }
}

extension AppState {
    enum PaletteSeed { case books, themes }

    /// Re-open the palette pre-filtered (used by "Switch book…", L("palette.cmd.theme")).
    func query(paletteFor seed: PaletteSeed) {
        paletteSeed = seed == .books ? "book " : ""
        paletteCommandMode = true
        paletteThemes = seed == .themes
        showPalette = true
    }

    func closeNoteIfOpen() {
        if isNoteOpen { closeNote() }
    }

    func toggleFloatingExplorer() {
        if showFloatingExplorer { closeFloatingExplorer() } else { openFloatingExplorer() }
    }
}
