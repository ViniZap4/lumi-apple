import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import LumiKit
import LumiUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    /// The window's size, so Settings opens in proportion to it (LUMI-198).
    @State private var windowSize = CGSize(width: 1200, height: 800)

    var body: some View {
        @Bindable var bound = appState
        // One surface (SPEC-PARTE2 §2): the note area (or the book home),
        // framed by a top line and a status line like a modal editor.
        // Navigation is the floating explorer; books switch from the chip.
        ShellMain()
        #if os(macOS)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // Zen: the note runs up under the (hidden) title bar, no strip.
        .ignoresSafeArea(.container, edges: appState.zen.isOn ? .top : [])
        #endif
        .background(theme.background)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .sheet(isPresented: $bound.showAddServer) {
            SignInSheet()
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $bound.showManageBooks) {
            ManageBooksSheet()
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(item: $bound.linkServerBook) { book in
            LinkServerSheet(book: book)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $bound.showNewBook) {
            CreateVaultSheet(onAddFolder: addVault)
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(isPresented: $bound.showBookSettings) {
            BookSettingsSheet()
                .environment(appState)
                .environment(\.theme, theme)
        }
        .sheet(item: $bound.deviceApproval, onDismiss: { appState.closeDeviceApproval() }) { model in
            DeviceApprovalSheet(model: model) { appState.closeDeviceApproval() }
                .environment(appState)
                .environment(\.theme, theme)
        }
        .fileImporter(
            isPresented: $bound.showLinkFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first { addVault(url: url) }
        }
        .task { await appState.bootstrapBooks(legacyRecords: legacySnapshots()) }
        .onChange(of: scenePhase) { _, phase in
            // Pick up books.yaml edits made by the TUI while we were away.
            if phase == .active {
                // The books and accounts files are shared: one window reloads them.
                if appState.isPrimaryWindow {
                    appState.books.reload()
                    appState.accounts.reload()
                    ThemeCenter.shared.library.refresh()
                }
                if appState.inicioVisible { appState.reloadInicio() }
            } else {
                // conversation drafts are saved at once when the app leaves (D4)
                for c in appState.noteConversations.values { c.flush() }
                for m in appState.p2Models.values { m.conversation.flush() }
            }
        }
        .onChange(of: appState.accounts.revision) { _, _ in
            // accounts.yaml changed (here or in the TUI): feeds + links.
            // Every window re-checks its cross-book panes; the primary
            // also restarts the feeds.
            if appState.isPrimaryWindow { Task { await appState.sharedAccountsChanged() } } else { appState.syncCrossBookPanes() }
        }
        .modifier(DeviceLinkPrompts())
        .modifier(BookListNotice())
        .background(ThemeAdding())
        .onChange(of: appState.preferences.explorerShowProjectFolders) { _, _ in appState.syncExplorerProjectFolders() }
        .onChange(of: appState.preferences.ctrlHJKLPanes) { _, on in
            appState.activeEditor?.paneKeys.ctrlHJKL = on
        }
        .onChange(of: appState.emptyBookSnapshot, initial: true) { _, _ in
            // No dead ends (HOME2): a book that arrives at showing nothing
            // gets the explorer at the right folder (AppState+EmptyBook).
            appState.settleEmptyBook()
        }
        .onChange(of: appState.explorer.tree.noteCount) { _, n in
            // Notes deleted / moved outside the app: their panes close.
            if n > 0 { appState.pruneDeletedPanes() }
        }
        .onChange(of: appState.remoteVaultsStore.openNotePhase) { _, _ in appState.publishEditorPhase() }
        .onChange(of: appState.remoteEditor.isDirty) { _, _ in appState.publishEditorPhase() }
        .onChange(of: appState.selectedRemoteNoteID) { _, _ in appState.publishEditorPhase() }
        .onChange(of: appState.remoteVaultsStore.notes) { _, notes in
            appState.explorer.updateRemote(notes: notes, loading: appState.remoteVaultsStore.isLoading)
            appState.learnRemoteMeta(notes)
        }
        // Frontmatter fetched with `/content` and board flags teach the
        // kind index of a bound book (LUMI-273).
        .onChange(of: appState.remoteVaultsStore.frontmatters) { _, _ in appState.learnRemoteFrontmatters() }
        .onChange(of: appState.remoteVaultsStore.kanbanFormats) { _, _ in appState.learnRemoteFrontmatters() }
        // restricted folders draw a lock (SPEC-ENTERPRISE §8, E5)
        .onChange(of: appState.remoteVaultsStore.folderRules, initial: true) { _, rules in
            appState.explorer.setFolderRules(rules)
        }
        .onChange(of: appState.remoteVaultsStore.isLoading) { _, loading in
            appState.explorer.updateRemote(notes: appState.remoteVaultsStore.notes, loading: loading)
        }
        .onChange(of: appState.sync.addedBanner) { _, banner in
            guard let banner else { return }
            appState.showToast(banner)
            appState.sync.addedBanner = nil
        }
        .onChange(of: appState.remoteVaultsStore.openSession?.hasPendingLocalChanges) { _, _ in
            appState.publishEditorPhase()
        }
        .onChange(of: appState.remoteVaultsStore.openSession?.remoteNotice) { _, notice in
            // A peer's edit split an emoji / was set aside (CRDT §15.3).
            guard let notice else { return }
            appState.showToast(notice.message, tone: notice.kind == .quarantined ? .warning : .info)
        }
        .onChange(of: appState.remoteVaultsStore.offlineNotice) { _, notice in
            guard let notice else { return }
            appState.showToast(notice, tone: .warning)
            appState.remoteVaultsStore.offlineNotice = nil
        }
        .modifier(OfflinePrompts())
    }

    /// VaultRecord rows for the one-shot books.yaml import.
    private func legacySnapshots() -> [LegacyVaultSnapshot] {
        let records = (try? modelContext.fetch(FetchDescriptor<VaultRecord>())) ?? []
        return records.map { record in
            let path = record.bookmarkData.flatMap { try? Bookmark.decode($0) }?.url.path
            return LegacyVaultSnapshot(record: record, resolvedPath: path)
        }
    }

    private func addVault(url: URL) {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? Bookmark.encode(url: url) else { return }
        guard let book = appState.books.addLocal(name: url.lastPathComponent, path: url.path, bookmark: bookmark) else {
            appState.registryRefused()
            return
        }
        Task { await appState.selectBook(book) }
    }
}

/// Main area: top line, content, status line, plus the palette, help and
/// toast overlays.
struct ShellMain: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var contentFrame: CGRect = .zero

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            // Zen: no strip at all — the note runs up under the
            // transparent title bar (RootView ignores the top safe area,
            // ZenWindowSurface drops the scroll pocket); the traffic
            // lights and the corner dock fade in over it on the hot corner.
            if !appState.zen.isOn {
                Hairline()
            }
            #else
            ShellTopLine()
            #endif
            #if !os(macOS)
            // macOS: single pane, the note bar's pieces live in the
            // window toolbar (one top bar in line with the traffic lights).
            if appState.isNoteOpen, !appState.isSplit {
                NoteBar().zenHidden()
            }
            #endif
            // Shared book with AI on: a persistent, calm notice (SPEC-AI §4.1).
            if let aiBanner = appState.aiBannerText {
                AIBookBanner(text: aiBanner)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { mainPaneMarker }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shellHintSpace)) } action: { frame in
                    contentFrame = frame
                }
                // Explorer ↔ reader ↔ editor: a short cross-fade with a
                // small lift (instant under Reduce Motion).
                .animation(appState.animation(.standard), value: appState.surface)
                .animation(appState.animation(.standard), value: appState.inicio.shown)
                // Settings: a full view over the panes (owner 2026-12-18:
                // pane views, not modals, like the web's one settings
                // screen); the status line under it keeps its keys.
                .overlay {
                    if appState.showSettings {
                        SettingsSheet()
                            .environment(appState)
                            .environment(\.theme, theme)
                            .transition(appState.transition(.opacity))
                    }
                }
                .animation(appState.animation(.standard), value: appState.showSettings)
                .overlay {
                    if let m = appState.unsentList, !appState.showSettings {
                        UnsentListView(model: m)
                            .transition(appState.transition(.opacity))
                            // it was behind Settings, or in another window's list
                            .onAppear { appState.reloadUnsentList() }
                            .onChange(of: appState.unsent.items) { _, _ in appState.reloadUnsentList() }
                            // an account that signs out hides its texts at once
                            .onChange(of: appState.accounts.authState) { _, _ in appState.reloadUnsentList() }
                    }
                }
            // One bottom bar: the command legend on the left, the
            // essential status compact on the right.
            ShellStatusLine().zenHidden()
        }
        // Depth: what is behind the floating explorer recedes (smaller,
        // softer, a touch desaturated) — it reads as *behind*, not gone.
        .lumiRecede(appState.showFloatingExplorer || appState.showPalette)
        // Under the floating explorer / palette / help / hints: the panes
        // take no pointer scrolling (a canvas would pan behind the panel).
        .environment(\.lumiOverlayCovering, appState.overlayCovering)
        .background(theme.background)
        .coordinateSpace(.named(shellHintSpace))
        // Cards, rows and nodes in LumiUI offer themselves to hint mode.
        .environment(\.lumiHints, appState.lumiHintRegistrar)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shellHintSpace)) } action: { frame in
            appState.hintRegistry.bounds = frame
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin in
            appState.hintRegistry.globalOrigin = origin
        }
        .overlay {
            // The floating explorer: the navigation (SPEC-PARTE2 §2).
            if appState.showFloatingExplorer {
                // The panel springs in from its trigger (FloatingPanel);
                // the exit is a short ease, faster than the entrance.
                FloatingExplorerOverlay()
                    .transition(appState.transition(.asymmetric(
                        insertion: .identity,
                        removal: .opacity.combined(with: .scale(scale: 0.98)).animation(appState.motionPolicy.exit)
                    )))
            }
        }
        .overlay {
            if let morph = appState.openMorph, appState.motionEnabled {
                OpenMorphGhost(morph: morph, target: contentFrame) { appState.openMorph = nil }
                    .id(morph.id)
            }
        }
        .overlay { HoverCardOverlay() }
        // The book switcher, hung under the chip (owner 2026-12-04).
        .overlay { BookSwitcherOverlay() }
        .modifier(ZenChrome())
        .overlay {
            if let session = appState.hintSession {
                HintOverlay(session: session)
                    .transition(appState.transition(.opacity))
            }
        }
        .animation(appState.animation(.standard), value: appState.showFloatingExplorer)
        .animation(appState.animation(.fast), value: appState.bookSwitcher == nil)
        .animation(appState.animation(.standard), value: appState.isSplit)
        #if os(macOS)
        .toolbar {
            if !appState.zen.isOn {
            // Left: the book chip (the switcher drops from it), the
            // explorer and where you are (folder / title, the title
            // renames on click).
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 6) {
                    ShellBookChip()
                    ExplorerButton()
                    ShellBreadcrumb(showsNote: true, omitBook: true)
                }
                .padding(.horizontal, 6)
                // Never under the traffic lights: AppKit keeps items it
                // laid out while the lights were hidden at x ≈ 0
                // (ToolbarPlacementTests); no inset in full screen.
                .clearsTrafficLights()
            }
            .glassHidden()
            // Right: not `.primaryAction` — with the title hidden
            // (`.hiddenTitleBar`) macOS lays it out right after
            // `.navigation`, packing everything on the left. A flexible
            // spacer pushes the actions to the trailing edge
            // (ToolbarPlacementTests).
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .automatic) {
                // Single pane: the note bar's actions (publish, Reading |
                // Live | Source, split preview, settings, Done). The sync
                // dot lives on the book chip.
                HStack(spacing: 6) {
                    if appState.isNoteOpen, !appState.isSplit, !appState.inicio.shown {
                        NoteBarActions()
                    }
                }
                .padding(.trailing, 6)
            }
            .glassHidden()
            }
        }
        #endif
        .overlay(alignment: .bottomTrailing) { ShellToastOverlay() }
        // The Mac's own AI: the panel at the trailing edge, the `ga` menu
        // and proposals over the note.
        .overlay(alignment: .trailing) { InAppAIPanelHost() }
        .overlay { InAppAIOverlay() }
        // An agent write waiting for this person: above everything else.
        .overlay { AIConfirmationOverlay() }
        .overlay {
            ZStack(alignment: .top) {
                if appState.showPalette || appState.showHelp {
                    Color.black.opacity(theme.isDark ? 0.38 : 0.16)
                        .ignoresSafeArea()
                        .onTapGesture {
                            appState.showPalette = false
                            appState.showHelp = false
                        }
                        .transition(appState.transition(.opacity))
                }
                if appState.showPalette {
                    CommandPalette()
                        .padding(.top, 90)
                        .lumiEnter(.overlay(from: .top), spring: .bouncy)
                        .transition(appState.transition(.asymmetric(
                            insertion: .identity,
                            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .top)).animation(appState.motionPolicy.exit)
                        )))
                } else if appState.showHelp {
                    KeymapHelpOverlay()
                        .padding(.top, 70)
                        .transition(appState.transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity)))
                }
            }
        }
        .overlay {
            // The template picker (SPEC-TEMPLATES §6.2), above the dates.
            if let request = appState.templatePicker {
                ZStack(alignment: .top) {
                    Color.black.opacity(theme.isDark ? 0.38 : 0.16)
                        .ignoresSafeArea()
                        .onTapGesture { appState.closeTemplatePicker() }
                    TemplatePicker(request: request)
                        .id(request.id)
                        .padding(.top, 90)
                        .lumiEnter(.overlay(from: .top), spring: .bouncy)
                }
                .transition(appState.transition(.opacity))
                .zIndex(2)
            }
        }
        .overlay {
            // The project sheet (SPEC-PROJECTS §4), like the agenda.
            if let model = appState.projectSheet {
                ZStack(alignment: .top) {
                    Color.black.opacity(theme.isDark ? 0.38 : 0.16)
                        .ignoresSafeArea()
                        .onTapGesture { model.cancelCreate() }
                    ProjectHost(model: model)
                }
                .transition(appState.transition(.opacity))
            } else if let picker = appState.projectPicker {
                ZStack(alignment: .top) {
                    Color.black.opacity(theme.isDark ? 0.3 : 0.12)
                        .ignoresSafeArea()
                        .onTapGesture { appState.projectPicker = nil }
                    ProjectPickerOverlay(request: picker)
                        .padding(.top, 90)
                        .lumiEnter(.overlay(from: .top), spring: .bouncy)
                }
                .transition(appState.transition(.opacity))
            }
        }
        .animation(appState.animation(.fast), value: appState.showPalette)
        .animation(appState.animation(.fast), value: appState.templatePicker?.id)
        .animation(appState.animation(.fast), value: appState.showHelp)
        .animation(appState.animation(.fast), value: appState.projectSheet != nil)
        .animation(appState.animation(.fast), value: appState.projectPicker != nil)
        .animation(appState.animation(.fast), value: appState.hintSession != nil)
        .animation(appState.animation(.standard), value: appState.preferences.showKeybindsBar)
        .lumiMotion(appState.motionPolicy)
        .environment(\.lumiDensity, appState.preferences.density)
        .environment(\.lumiLineNumbersInLive, appState.preferences.lineNumbersInLive)
        .environment(\.lumiSuggestInSource, appState.preferences.suggestInSource)
        .environment(\.lumiSuggestInLive, appState.preferences.suggestInLive)
        .environment(\.lumiSuggestStore, appState.configuredSuggestStore)
        .environment(\.lumiAttachmentUploader, appState.editorAttachmentUploader)
        .environment(\.lumiSuggestOptions, SuggestOptions(words: appState.preferences.suggestWords,
                                                         snippets: appState.preferences.suggestSnippets,
                                                         closers: appState.preferences.suggestClosers,
                                                         linkFormat: appState.preferences.linkFormat))
        #if !os(macOS)
        .focusable()
        .onKeyPress(phases: [.down, .repeat]) { press in
            guard appState.surface != .explorer, var k = KeyStroke(press: press) else { return .ignored }
            k.isRepeat = press.phase == .repeat
            return appState.handleShellKey(k) ? .handled : .ignored
        }
        #endif
    }

    /// Thin accent line on the main area while it has the keyboard and
    /// another pane shows (the split marks its own sides).
    @ViewBuilder
    private var mainPaneMarker: some View {
        let pane = appState.focusedPane
        if appState.showsPaneMarker, let pane, pane == appState.mainPane, appState.splitFocusMarker == nil {
            Rectangle()
                .fill(theme.primary.opacity(0.85))
                .frame(height: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var content: some View {
        if appState.inicio.shown {
            InicioHost()
                .transition(appState.transition(.opacity.combined(with: .offset(y: -6))))
        } else if !appState.isNoteOpen, appState.paneSurface(appState.primaryLeaf) != nil {
            DatesPane(leaf: appState.primaryLeaf)
                .transition(appState.transition(.opacity.combined(with: .scale(scale: 0.985))))
        } else if appState.isNoteOpen {
            NoteArea()
                .transition(appState.transition(.opacity.combined(with: .offset(y: 8))))
        } else if let vaultID = appState.selectedVaultID, let book = appState.books.book(vaultID) {
            if appState.session != nil {
                BookHome(book: book)
                    .transition(appState.transition(.opacity.combined(with: .offset(y: -6))))
            } else {
                BookUnavailableView(book: book)
            }
        } else if let remoteID = appState.selectedRemoteVaultID, let book = appState.openBook {
            if appState.remoteVaultsStore.vaults.contains(where: { $0.id == remoteID }) {
                BookHome(book: book)
                    .transition(appState.transition(.opacity.combined(with: .offset(y: -6))))
            } else {
                BookUnavailableView(book: book)
            }
        } else {
            // No book open: Início (HOME.md).
            InicioHost()
                .transition(appState.transition(.opacity.combined(with: .offset(y: -6))))
        }
    }
}


#if os(macOS)
extension ToolbarContent {
    /// Plain toolbar content on macOS 26 (no Liquid Glass capsule).
    @ToolbarContentBuilder
    func glassHidden() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
#endif

/// Questions about a book that leaves its server with edits the server has
/// not answered about.
private struct BookPrompts: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                L(appState.bookLeavePrompt?.unlinks == true ? "sync.leave.unlink_title" : "sync.leave.remove_title"),
                isPresented: Binding(get: { appState.bookLeavePrompt != nil }, set: { if !$0 { appState.bookLeavePrompt = nil } }),
                titleVisibility: .visible,
                presenting: appState.bookLeavePrompt
            ) { prompt in
                Button(L(prompt.unlinks ? "sync.leave.unlink" : "sync.leave.remove"), role: .destructive) {
                    if prompt.unlinks {
                        appState.unlinkBook(prompt.book, anyway: true)
                    } else {
                        appState.removeBook(prompt.book, anyway: true)
                    }
                }
                Button(L("account.withheld.wait"), role: .cancel) {}
            } message: { prompt in
                Text(L("sync.leave.message", prompt.count) + appState.withheldHint(prompt.book.accountKey))
            }
            .confirmationDialog(
                L("sync.switch.title"),
                isPresented: Binding(get: { appState.switchPrompt != nil }, set: { if !$0 { appState.switchPrompt = nil } }),
                titleVisibility: .visible,
                presenting: appState.switchPrompt
            ) { prompt in
                Button(L("sync.switch.anyway")) { Task { await appState.switchServer(prompt.bookID, to: prompt.to, anyway: true) } }
                Button(L("books.common.cancel"), role: .cancel) {}
            } message: { prompt in
                Text(L("sync.switch.withheld", prompt.count) + appState.withheldHint(appState.books.book(prompt.bookID)?.accountKey))
            }
    }
}

/// Decisions owed before offline data leaves the device: sign out /
/// remove an account with pending edits, and texts that can no longer be
/// synced (export or discard).
private struct OfflinePrompts: ViewModifier {
    @Environment(AppState.self) private var appState
    @State private var swapping = false

    func body(content: Content) -> some View {
        content
            .modifier(BookPrompts())
            .confirmationDialog(
                accountTitle,
                isPresented: Binding(get: { appState.accountActionPrompt != nil },
                                     set: { if !$0 { appState.accountActionPrompt = nil } }),
                titleVisibility: .visible,
                presenting: appState.accountActionPrompt
            ) { prompt in
                switch prompt.kind {
                case .signOut, .signOutEverywhere:
                    // Someone else may use this device: what stays is said,
                    // and it can leave with the session.
                    let everywhere = prompt.kind == .signOutEverywhere
                    Button(L("account.sign_out.keep")) { Task { await appState.performSignOut(prompt.key, everywhere: everywhere) } }
                        .keyboardShortcut(.defaultAction)
                    Button(L("account.sign_out.export")) { Task { await appState.performSignOut(prompt.key, everywhere: everywhere, texts: .export) } }
                    Button(L("account.sign_out.erase"), role: .destructive) {
                        Task { await appState.performSignOut(prompt.key, everywhere: everywhere, texts: .erase) }
                    }
                case .remove:
                    Button(L("account.remove.export")) {
                        Task { await appState.performRemoveAccount(prompt.key, export: true) }
                    }
                    Button(L("account.remove.no_export"), role: .destructive) {
                        Task { await appState.performRemoveAccount(prompt.key, export: false) }
                    }
                }
                Button(L("books.common.cancel"), role: .cancel) {}
            } message: { prompt in
                switch prompt.kind {
                case .signOut, .signOutEverywhere:
                    Text(L("account.sign_out.pending", prompt.pending.total, appState.accountDisplay(prompt.key)) + " " + prompt.pending.message
                        + withheld(prompt))
                case .remove:
                    Text(L("account.remove.pending", prompt.pending.total) + withheld(prompt))
                }
            }
            .sheet(item: Binding(get: { appState.linksPrompt }, set: { appState.linksPrompt = $0 })) { prompt in
                LinksPromptSheet(prompt: prompt) { on in
                    appState.linksPrompt = nil
                    prompt.run(on)
                } onCancel: {
                    appState.linksPrompt = nil
                }
            }
            .confirmationDialog(
                L("sync.recovery.title"),
                isPresented: Binding(get: { appState.recovery.current != nil && !swapping },
                                     set: { if !$0 { nextRecovery() } }),
                titleVisibility: .visible,
                presenting: appState.recovery.current
            ) { prompt in
                if prompt.isHidden {
                    Button(L("sync.recovery.see_list")) { appState.openUnsentList() }
                } else {
                    Button(L("sync.recovery.export")) { appState.exportRecovered(prompt.notes) }
                    Button(L("sync.recovery.discard"), role: .destructive) { appState.discardRecovered(prompt.notes) }
                }
                Button(L("sync.recovery.later"), role: .cancel) {}
            } message: { prompt in
                Text(prompt.message)
            }
            .confirmationDialog(
                L("account.unread.title"),
                isPresented: Binding(get: { appState.unreadPrompt != nil }, set: { if !$0 { appState.unreadPrompt = nil } }),
                titleVisibility: .visible,
                presenting: appState.unreadPrompt
            ) { prompt in
                Button(L("account.unread.go_on")) {
                    Task {
                        if prompt.kind == .remove {
                            await appState.performRemoveAccount(prompt.key, export: true, withoutUnread: true)
                        } else {
                            await appState.performSignOut(prompt.key, everywhere: prompt.kind == .signOutEverywhere, texts: .export, withoutUnread: true)
                        }
                    }
                }
                Button(L("sync.recovery.see_list")) { appState.openUnsentList() }
                Button(L("books.common.cancel"), role: .cancel) {}
            } message: { prompt in
                Text(prompt.message)
            }
            .confirmationDialog(
                L("account.withheld.title"),
                isPresented: Binding(get: { appState.withheldPrompt != nil }, set: { if !$0 { appState.withheldPrompt = nil } }),
                titleVisibility: .visible,
                presenting: appState.withheldPrompt
            ) { prompt in
                let everywhere = prompt.kind == .signOutEverywhere
                if prompt.canKeep {
                    Button(L(prompt.kind == .remove ? "account.withheld.only_sign_out" : "account.sign_out.keep")) {
                        Task { await appState.performSignOut(prompt.key, everywhere: everywhere) }
                    }
                }
                Button(L(prompt.kind == .remove ? "account.withheld.erase_remove" : "account.withheld.erase_sign_out"), role: .destructive) {
                    Task {
                        if prompt.kind == .remove {
                            await appState.performRemoveAccount(prompt.key, export: true, withoutUnread: prompt.withoutUnread, eraseWithheld: true)
                        } else {
                            await appState.performSignOut(prompt.key, everywhere: everywhere, texts: .export, withoutUnread: prompt.withoutUnread, eraseWithheld: true)
                        }
                    }
                }
                Button(L("account.withheld.wait"), role: .cancel) {}
            } message: { prompt in
                Text(L("account.withheld.message", prompt.count) + appState.withheldHint(prompt.key))
            }
    }

    /// What erasing does to edits that cannot be exported, when there are any.
    private func withheld(_ prompt: AccountActionPrompt) -> String {
        guard let said = prompt.pending.withheldMessage else { return "" }
        return " " + said + appState.withheldHint(prompt.key)
    }

    /// The next prompt shows once this one is off the screen.
    private func nextRecovery() {
        guard !swapping else { return }
        swapping = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            let store = appState.remoteVaultsStore.replicaStore ?? .shared
            appState.recovery.next { store.hasRecovered($0) }
            AppWindows.shared.putOffTexts.formUnion(appState.recovery.putOff)
            swapping = false
        }
    }

    private var accountTitle: String {
        switch appState.accountActionPrompt?.kind {
        case .remove:
            let who = appState.accountActionPrompt.map { appState.accountDisplay($0.key) } ?? ""
            #if os(macOS)
            return L("account.remove.title", who)
            #else
            return L("account.remove.title_device", who)
            #endif
        default: return L("account.sign_out.title")
        }
    }
}

/// `books.yaml` cannot be written, or cannot be read whole: the person hears
/// it when it happens, not at the next change that fails.
private struct BookListNotice: ViewModifier {
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.onChange(of: appState.books.readOnlyReason, initial: true) { _, why in
            if let why, appState.isPrimaryWindow { appState.showToast(why, tone: .warning) }
        }
    }
}
