import SwiftUI
import LumiKit
import LumiUI

/// One palette row.
struct PaletteItem: Identifiable {
    enum Kind { case note, book, command, theme }
    let id: String
    let kind: Kind
    let title: String
    var subtitle: String = ""
    var shortcut: String = ""
    /// Extra words the fuzzy matcher sees (`:book`, `q`, …).
    var aliases: String = ""
    /// Kind glyph of a note (board / canvas).
    var symbol: String?
    let run: @MainActor () -> Void

    var icon: String {
        if let symbol { return symbol }
        switch kind {
        case .note: return "doc.text"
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
                    .foregroundStyle(theme.accent)
                TextField("", text: $query, prompt: Text(appState.paletteCommandMode ? "command" : "open a note, book or command")
                    .foregroundStyle(theme.textDim.opacity(0.8)))
                    .textFieldStyle(.plain)
                    .font(ShellFont.palette)
                    .foregroundStyle(theme.text)
                    .focused($focused)
                    // `Space ;`: a leading `;` turns the palette into lumi's
                    // command line (`:` is vim only, owner 2026-12-01).
                    .onChange(of: query) { _, q in
                        if !appState.paletteCommandMode, q == ";" {
                            query = ""
                            appState.paletteCommandMode = true
                        } else if !appState.paletteCommandMode, let c = LeaderCommand.forPaletteQuery(q),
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
                Text("no match")
                    .font(ShellFont.chrome)
                    .foregroundStyle(theme.textDim)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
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
                    .onChange(of: selection) { _, s in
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
        .onChange(of: query) { _, _ in selection = 0 }
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon)
                .font(.system(size: 11))
                .foregroundStyle(selected ? theme.accent : theme.textDim)
                .frame(width: 16)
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
        if q.hasPrefix(":") { q.removeFirst() }
        let commands = commandItems
        let books = bookItems
        if q.isEmpty {
            return appState.paletteCommandMode ? commands : commands + books
        }
        let themes = themeItems
        let notes = noteItems
        let pool = appState.paletteCommandMode ? commands + books + themes + notes : notes + books + commands + themes
        return Array(FuzzyMatch.rank(pool, query: q, key: \.matchKey).prefix(80))
    }

    private var noteItems: [PaletteItem] {
        let all = appState.explorer.tree.allNotes
        let kinds = all.map { appState.entryKind($0) }
        let names = NoteKind.disambiguated(zip(all, kinds).map { (title: $0.name, kind: $1) })
        return zip(all, zip(kinds, names)).map { entry, kn in
            PaletteItem(id: "n:" + entry.key, kind: .note, title: kn.1,
                        subtitle: NoteTree.dirOf(entry.path), aliases: kn.0.suffix, symbol: kn.0.symbol) {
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

    private var bookItems: [PaletteItem] {
        let flat = BookSwitcherOrder.flattened(appState.books.books)
        return flat.enumerated().map { i, book in
            let host = book.serverURL.map(ServerURL.displayHost) ?? "this device"
            return PaletteItem(id: "b:" + book.id, kind: .book, title: book.name,
                               subtitle: host, shortcut: i < 9 ? "⌃\(i + 1)" : "", aliases: "book switch") {
                Task { await appState.selectBook(book) }
            }
        }
    }

    private var themeItems: [PaletteItem] {
        LumiTheme.allCases.map { t in
            PaletteItem(id: "t:" + t.rawValue, kind: .theme, title: "Theme: " + t.tokens.name,
                        subtitle: t == appState.theme ? "current" : "", aliases: "colorscheme") {
                appState.theme = t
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
        cmd("inicio", "Início", LeaderCommand.goHome.hint,
            aliases: "inicio home início começo hoje recentes livros greeting tela inicial") { appState.showInicio() }
        if open {
            if appState.can("note.create") {
                cmd("new-note", "New note", "a " + LeaderCommand.newNote.hint, aliases: "create add nova nota") {
                    appState.runLeader(.newNote)
                }
                cmd("new-board", "Novo quadro (kanban)…", LeaderCommand.newBoard.hint,
                    aliases: "create new board kanban obsidian lanes cards novo") { appState.runLeader(.newBoard) }
                cmd("new-from-template", "Nova nota a partir de modelo…", LeaderCommand.newFromTemplate.hint,
                    aliases: "modelo template criar create nova nota new obsidian templates") { appState.runLeader(.newFromTemplate) }
            }
            if appState.focusedTemplateEditor != nil {
                cmd("insert-template", "Inserir modelo…", LeaderCommand.insertTemplate.hint,
                    aliases: "modelo template inserir insert cursor obsidian templates") { appState.runLeader(.insertTemplate) }
                cmd("task-promote", "Transformar tarefa em nota", LeaderCommand.promoteTask.hint,
                    aliases: "tarefa task nota note promover promote lembrete reminder transformar") { appState.runLeader(.promoteTask) }
                cmd("task-toggle", "Marcar / desmarcar tarefa", LeaderCommand.toggleTask.hint,
                    aliases: "tarefa task toggle concluir check done marcar") { appState.runLeader(.toggleTask) }
            }
            // The Mac's AI: no entry at all while it is off (SPEC-KEYMAP §3.1).
            if appState.inAppAI.isOn {
                cmd("ai-ask", "IA: conversar sobre a nota", LeaderCommand.aiAsk.hint,
                    aliases: "ia ai perguntar ask chat conversa assistente claude apple intelligence") { appState.openAIPanel(note: true) }
                cmd("ai-book", "IA: conversar sobre o livro", aliases: "ia ai livro book chat conversa") { appState.openAIPanel(note: false) }
                if appState.isNoteOpen {
                    cmd("ai-summarize", "IA: resumir a nota", LeaderCommand.aiSummarize.hint,
                        aliases: "ia ai resumo summary resumir") { appState.aiSummarizeNote() }
                }
                if appState.isNoteOpen {
                    cmd("ai-document", "IA: documentar (organizar a nota)", LeaderCommand.aiDocument.hint,
                        aliases: "ia ai documentar documento document organizar estruturar") { appState.aiDocumentNote() }
                    cmd("ai-canvas", "IA: canvas a partir do texto", LeaderCommand.aiCanvas.hint,
                        aliases: "ia ai canvas mapa mental mind map conceitos") { appState.aiCanvasFromSelection() }
                    cmd("ai-review", "IA: revisar a nota", LeaderCommand.aiReview.hint,
                        aliases: "ia ai revisar review revisão critica feedback") { appState.aiReviewNote() }
                }
                if appState.inAppAI.settings.helperTitleTags, appState.isNoteOpen {
                    cmd("ai-title-tags", "IA: sugerir título e tags", aliases: "ia ai titulo title tags sugerir") { appState.aiSuggestTitleTags() }
                }
                if appState.inAppAI.settings.helperCardsFromText, appState.focusedTemplateEditor != nil {
                    cmd("ai-cards", "IA: gerar cartões a partir do texto", LeaderCommand.aiCards.hint,
                        aliases: "ia ai cartoes cards kanban gerar") { appState.aiCardsFromSelection() }
                }
                if appState.inAppAI.settings.helperSprintSummary, appState.isNoteOpen {
                    cmd("ai-sprint", "IA: resumo do sprint", aliases: "ia ai sprint resumo status") { appState.aiSprintSummary() }
                }
            }
            cmd("folder-settings", "Pastas e modelos (regras de pasta)",
                aliases: "pastas folders regras rules modelos templates configurações livro book settings") {
                appState.openBookSettings(.folders)
            }
            cmd("agenda", "Agenda", LeaderCommand.agenda.hint,
                aliases: "agenda tarefas prazos datas due tasks atrasadas hoje próximos lembretes reminders") { appState.openDates(.agenda) }
            cmd("calendar", "Calendário", LeaderCommand.calendar.hint,
                aliases: "calendário calendar mês semana month week datas") { appState.openDates(.calendar) }
            cmd("calendar-split", "Calendário ao lado", aliases: "calendário calendar ao lado split :vcalendario") { appState.openDates(.calendar, split: true) }
            cmd("agenda-split", "Agenda ao lado", aliases: "agenda ao lado split :vagenda") { appState.openDates(.agenda, split: true) }
            cmd("calendar-books", appState.calendarBooks.on ? "Calendário: só este livro" : "Calendário: todos os livros",
                aliases: "calendário calendar todos os livros all books agenda") {
                if !appState.dates.isOpen { appState.openDates(.calendar) }
                appState.toggleCalendarBooks()
            }
            if appState.isNoteOpen, let p = appState.panePath(appState.focusedLeaf), appState.projectOfBoard(p, leaf: appState.focusedLeaf) != nil {
                cmd("convert-issues", "Converter cartões em issues", aliases: "converter cartões issues promover card promote projeto board") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey(KanbanBoardModel.convertKey))
                }
            }
            cmd("today", "Hoje (nota diária)", LeaderCommand.today.hint,
                aliases: "hoje today daily diário nota diária journal") { appState.openDaily() }
            // The project sheet (SPEC-PROJECTS §4; SPEC-KEYMAP §6).
            cmd("project", "Projeto", LeaderCommand.project.hint, aliases: "projeto project scrum gestão painel :projeto") { appState.runLeader(.project) }
            cmd("project-backlog", "Projeto: Backlog", LeaderCommand.projectBacklog.hint, aliases: "backlog projeto :backlog") { appState.runLeader(.projectBacklog) }
            cmd("project-plan", "Projeto: Planejar sprint", LeaderCommand.projectPlan.hint, aliases: "planejar sprint planning capacidade") { appState.runLeader(.projectPlan) }
            cmd("project-sprint", "Projeto: Sprint atual", LeaderCommand.projectSprint.hint, aliases: "sprint burndown fechar :sprint") { appState.runLeader(.projectSprint) }
            cmd("project-roadmap", "Projeto: Roadmap", LeaderCommand.projectRoadmap.hint, aliases: "roadmap linha do tempo marcos épicos timeline :roadmap") { appState.runLeader(.projectRoadmap) }
            cmd("project-issues", "Projeto: Issues", LeaderCommand.projectIssues.hint, aliases: "issues tabela tarefas :issues") { appState.runLeader(.projectIssues) }
            cmd("project-reports", "Projeto: Relatórios", LeaderCommand.projectReports.hint, aliases: "relatórios relatorios velocidade burndown burn-up reports :relatorios") { appState.runLeader(.projectReports) }
            if appState.can("note.create") {
                cmd("project-new", "Novo projeto…", LeaderCommand.newProject.hint, aliases: "novo projeto new project criar") { appState.runLeader(.newProject) }
                cmd("sprint-new", "Novo sprint…", LeaderCommand.newSprint.hint, aliases: "novo sprint new sprint criar") { appState.runLeader(.newSprint) }
                cmd("milestone-new", "Novo marco…", LeaderCommand.newMilestone.hint, aliases: "novo marco milestone criar") { appState.runLeader(.newMilestone) }
                cmd("epic-new", "Novo épico…", LeaderCommand.newEpic.hint, aliases: "novo épico epico epic criar") { appState.runLeader(.newEpic) }
                cmd("issue-new", "Nova issue…", LeaderCommand.newIssue.hint, aliases: "nova issue new issue tarefa criar") { appState.runLeader(.newIssue) }
            }
            if appState.openNoteKind == .canvas {
                cmd("canvas-timeline", "Canvas: linha do tempo", aliases: "timeline layout datas organizar por data") {
                    appState.canvasTimeline()
                }
            }
            cmd("book-settings", "Book settings", "⌥⌘,", aliases: "book members roles invites audit rename delete") {
                appState.showBookSettings = true
            }
            cmd("sync", "Sync now", "R", aliases: "refresh reload") { appState.refreshBook() }
            if appState.panePath(appState.focusedLeaf) != nil {
                cmd("copy-heading-link", "Copiar link para este título", LeaderCommand.copyHeadingLink.hint,
                    aliases: "copy link heading title section anchor wikilink título seção") {
                    appState.runLeader(.copyHeadingLink)
                }
                cmd("copy-block-link", "Copiar link para este bloco", LeaderCommand.copyBlockLink.hint,
                    aliases: "copy link block reference ^id bloco referência") {
                    appState.runLeader(.copyBlockLink)
                }
                cmd("links-convert-note", "Converter wikilinks em links markdown (nota)", ":links convert",
                    aliases: "convert wikilinks markdown links explicit path converter nota") {
                    appState.convertLinksInFocusedNote()
                }
            }
            cmd("links-convert-book", "Converter wikilinks em links markdown (livro todo)", ":links convert book",
                aliases: "convert wikilinks markdown links explicit path converter livro book all") {
                appState.convertLinksInBook()
            }
            cmd("hidden", appState.preferences.explorerShowHidden ? "Hide hidden files" : "Show hidden files", ".", aliases: "dotfiles") {
                appState.preferences.explorerShowHidden.toggle()
                appState.explorer.setShowHidden(appState.preferences.explorerShowHidden)
            }
            cmd("preview", appState.preferences.explorerShowPreview ? "Hide preview column" : "Show preview column", "zp") {
                appState.preferences.explorerShowPreview.toggle()
            }
        }
        if open {
            cmd("explorer", "Explorer", "-", aliases: "files browse navigate floating yazi :explore") {
                appState.openFloatingExplorer()
            }
        }
        if appState.isNoteOpen {
            cmd("vsplit", "Split vertically (:vsplit)", "⌃w v", aliases: "pane window side by side") { appState.splitPane(.vertical) }
            cmd("hsplit", "Split horizontally (:split)", "⌃w s", aliases: "pane window stacked below") { appState.splitPane(.horizontal) }
            if appState.isSplit {
                cmd("close-pane", "Close pane", "⌃w q", aliases: "pane window :close") { appState.closeFocusedPane() }
                cmd("only-pane", "Keep only this pane", "⌃w o", aliases: "pane window :only") { appState.onlyPane() }
                cmd("equal-panes", "Equalize panes", "⌃w =", aliases: "pane window resize") { appState.performLayout(.equalize) }
                cmd("zoom-pane", appState.isZoomed ? "Unzoom pane" : "Zoom pane", "⌃w z",
                    aliases: "pane window maximize focus tmux fullscreen :zoom") { appState.toggleZoom() }
            }
            cmd("lumi-link", "Copy lumi:// link to this note", aliases: "deep link url share open copy") { appState.copyLumiLink() }
            cmd("edit", appState.noteViewMode == .reading ? "Edit mode" : "Read mode", "⌘E", aliases: "toggle reading") { appState.toggleEditing() }
            if appState.openNoteKind == .canvas {
                cmd("canvas-zoom-in", "Canvas: zoom in", "+ = zi ⌘+", aliases: "magnify bigger") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("+"))
                }
                cmd("canvas-zoom-out", "Canvas: zoom out", "_ zo ⌘-", aliases: "smaller") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("_"))
                }
                cmd("canvas-fit", "Canvas: fit", "0 zf", aliases: "zoom fit all reset") {
                    _ = appState.structuredKeySinks[appState.focusedLeaf]?(StructuredKey("0"))
                }
            }
            if appState.openNoteKind != .markdown {
                cmd("structured-reading", "Reading (read-only \(appState.openNoteKind == .canvas ? "canvas" : "board"))", "q",
                    aliases: "view mode read only navigate") { appState.setNoteViewMode(.reading) }
                cmd("structured-edit", "Edit \(appState.openNoteKind == .canvas ? "canvas" : "board")", "e",
                    aliases: "view mode interactive move drag") {
                    appState.setNoteViewMode(NoteViewMode.editView(for: appState.openNoteKind, markdown: .live))
                }
            }
            cmd("close", "Back to explorer", "q", aliases: "close quit") { appState.closeNote() }
            cmd("live", "Live Preview", ":live", aliases: "wysiwyg render inline edit mode") { appState.setNoteViewMode(.live) }
            cmd("source", "Source mode", ":source", aliases: "raw markdown edit mode") { appState.setNoteViewMode(.source) }
            cmd("split-preview", appState.splitPreviewShown ? "Hide split preview" : "Show split preview",
                "\\p", aliases: "preview split side by side render :preview") { appState.toggleSplitPreview() }
        }
        if appState.surface == .reader {
            cmd("hints", "Click by label (hints)", "F", aliases: "hint mode vimium mouse") {
                // After the palette closes, so its rows aren't labelled.
                Task { @MainActor in appState.startHints() }
            }
        }
        cmd("switch-book", "Trocar de livro…", "gb", aliases: "livros books switch book open accounts contas") {
            appState.openBookSwitcher()
        }
        cmd("hover", appState.preferences.hoverPreviews ? "Turn off hover link previews" : "Turn on hover link previews", "K",
            aliases: "preview link card popover") {
            appState.preferences.hoverPreviews.toggle()
        }
        cmd("new-book", "New book…", aliases: "create book vault") { appState.showNewBook = true }
        cmd("link-folder", "Link folder…", aliases: "local folder open add") { appState.showLinkFolder = true }
        cmd("manage-books", "Manage books…", aliases: "books remove reorder") { appState.showManageBooks = true }
        cmd("add-server", "Add server / account…", aliases: "sign in login account") {
            appState.signInPrefill = nil
            appState.showAddServer = true
        }
        cmd("theme", "Theme…", aliases: "colorscheme appearance") { appState.query(paletteFor: .themes) }
        cmd("settings", "Settings", "⌘,", aliases: "preferences vim escape vimrc :settings") { appState.showSettings = true }
        cmd("legend", appState.preferences.showKeybindsBar ? "Hide command legend" : "Show command legend", aliases: "view keys hints which-key") {
            appState.preferences.showKeybindsBar.toggle()
        }
        cmd("zen", appState.zen.isOn ? "Sair do modo zen" : "Modo zen", "\\z ⌃⌘Z",
            aliases: "zen focus minimal distraction free chrome hide bars traffic lights :zen") { appState.zen.toggle() }
        cmd("keys", "Keyboard shortcuts", "?", aliases: "help keymap") { appState.showHelp = true }
        cmd("offline-copies", "Offline copies…", aliases: "recover conflict pending export offline") {
            appState.showRecoveredNotes()
        }
        for acc in appState.accounts.accounts where appState.accounts.state(acc.key).isSignedIn {
            cmd("signout-" + acc.key.description, "Sign out \(acc.key.description)", aliases: "logout account") {
                appState.requestSignOut(acc.key)
            }
        }
        for acc in appState.accounts.accounts where appState.accounts.state(acc.key).isSignedIn {
            cmd("signout-mac-" + acc.key.description, "Sign out \(acc.key.description) on this Mac (app + Terminal)",
                aliases: "logout account everywhere terminal tui sair neste mac") {
                appState.requestSignOutEverywhere(acc.key)
            }
        }
        #if os(macOS)
        for acc in appState.accounts.accounts where !appState.accounts.state(acc.key).isSignedIn {
            cmd("link-terminal-" + acc.key.description, "Link \(acc.key.description) from the Terminal (lumi)",
                aliases: "sign in login account tui terminal ligar") {
                appState.linkFromTerminal(acc.key)
            }
        }
        #endif
        for acc in appState.accounts.accounts where !appState.accounts.state(acc.key).isSignedIn {
            cmd("signin-" + acc.key.description, "Sign in \(acc.key.description)", aliases: "login account") {
                appState.signInPrefill = acc.key
                appState.showAddServer = true
            }
        }
        for acc in appState.accounts.accounts {
            cmd("remove-" + acc.key.description, "Remove account \(acc.key.description) from this device", aliases: "account forget delete") {
                appState.requestRemoveAccount(acc.key)
            }
        }
        return out
    }
}

extension AppState {
    enum PaletteSeed { case books, themes }

    /// Re-open the palette pre-filtered (used by "Switch book…", "Theme…").
    func query(paletteFor seed: PaletteSeed) {
        paletteSeed = seed == .books ? "book " : "theme "
        paletteCommandMode = true
        showPalette = true
    }

    func closeNoteIfOpen() {
        if isNoteOpen { closeNote() }
    }

    func toggleFloatingExplorer() {
        if showFloatingExplorer { closeFloatingExplorer() } else { openFloatingExplorer() }
    }
}
