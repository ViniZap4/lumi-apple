import SwiftUI
import SwiftData
import LumiKit
import LumiUI

@main
struct LumiApp: App {
    /// The first window's state (the menu bar needs one before any window).
    private let primary = AppWindows.shared.createPrimary()

    static let sharedContainer: ModelContainer = {
        do {
            return try VaultModelContainer.make()
        } catch {
            fatalError("Failed to create vault model container: \(error)")
        }
    }()

    var body: some Scene {
        // One scene model per window (SPEC-NAVEGACAO §5): each window owns
        // an AppState slice; the first one is the primary.
        WindowGroup(id: "lumi") {
            LumiWindowRoot()
        }
        .handlesExternalEvents(matching: ["lumi"])
        .modelContainer(Self.sharedContainer)
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1200, height: 760)
        .commands { LumiCommands() }
        #endif
    }
}

/// One window: its AppState, theme and the root view.
struct LumiWindowRoot: View {
    /// Lazy: SwiftUI may re-run this view's init; only the first holder is
    /// kept, and it creates the window's state on first use.
    @State private var holder = WindowStateHolder()
    @Environment(\.openWindow) private var openWindow
    #if !os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif

    var body: some View {
        let appState = holder.state
        let active = appState.theme
        // System controls follow the theme's own appearance. The Mac reads
        // the system from NSApp, so pinning the window hides nothing; iOS
        // learns it from the environment and leaves `auto` alone.
        #if os(macOS)
        let scheme: ColorScheme? = active.info.appearance == .dark ? .dark : .light
        #else
        let scheme: ColorScheme? = appState.preferences.themeMode == .auto ? nil : active.info.appearance == .dark ? .dark : .light
        #endif
        RootView()
            .environment(appState)
            .environment(\.theme, active.tokens)
            .environment(\.markdownHrStyle, appState.preferences.hrStyle)
            // "Cores por tipo" (SPEC-CORES-TIPOS §11).
            .environment(\.kindTones, appState.preferences.kindTones)
            // Dates, numbers and plurals follow the "Idioma / Language"
            // setting (L10n); reading it here keeps the scene live.
            .environment(\.locale, L10n.locale)
            // "Mostrar ícones de sites nos links" (off → globe).
            .onChange(of: appState.preferences.showLinkFavicons, initial: true) { _, on in
                FaviconCenter.shared.enabled = on
                if !on { FollowedHosts.shared.forgetAll() }
            }
            .preferredColorScheme(scheme)
            .tint(active.tokens.primary)
            #if !os(macOS)
            .onChange(of: colorScheme, initial: true) { _, s in
                if appState.preferences.themeMode == .auto { ThemeCenter.shared.systemChanged(isDark: s == .dark) }
            }
            #endif
            // lumi://open… (SPEC-PARTE2 §8) and files from Finder "Abrir
            // com" / the Dock icon (SPEC-NAVEGACAO §7): this window handles
            // them, never another.
            .onOpenURL { url in
                if url.isFileURL { appState.openFromFinder(url) } else { appState.handleOpenURL(url) }
            }
            .handlesExternalEvents(preferring: ["lumi"], allowing: ["lumi"])
            .focusedSceneValue(\.lumiWindowState, appState)
            #if canImport(AppKit)
            .background(WindowAccessor(state: appState))
            #endif
            .onAppear {
                AppWindows.shared.opener = { openWindow(id: "lumi") }
                ThemeCenter.shared.follow()
                // what notes brought from other sites in earlier runs
                Task.detached(priority: .utility) { RemoteMedia.sweepFiles() }
            }
    }
}

@MainActor
final class WindowStateHolder {
    lazy var state: AppState = AppWindows.shared.makeState()
}

#if os(macOS)
/// The menu bar. Its actions run on the window in front.
struct LumiCommands: Commands {
    @FocusedValue(\.lumiWindowState) private var focused: AppState?

    private var appState: AppState { focused ?? AppWindows.shared.createPrimary() }

    var body: some Commands {
        // About lumi: the standard panel, with the license as credits.
        CommandGroup(replacing: .appInfo) {
            Button(L("menu.about")) {
                let credits = NSAttributedString(
                    string: L("menu.license"),
                    attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                 .foregroundColor: NSColor.secondaryLabelColor]
                )
                NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button(L("menu.settings")) { appState.showSettings = true }
                .keyboardShortcut(",", modifiers: [.command])
        }
        // File: a new window starts calm (⌘⇧N); ⌘O opens a loose file.
        CommandGroup(replacing: .newItem) {
            Button(L("nav.window.new")) { appState.openNewWindow() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(L("nav.file.open_menu")) { appState.chooseFileToOpen() }
                .keyboardShortcut("o", modifiers: [.command])
        }
        CommandGroup(replacing: .sidebar) {
            Button(L("menu.explorer")) { appState.toggleFloatingExplorer() }
                .keyboardShortcut("\\", modifiers: [.command])
            Button(L("menu.switch_book")) { appState.openBookSwitcher() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Toggle(L("menu.zen"), isOn: Binding(get: { appState.zen.isOn }, set: { appState.zen.set($0) }))
                .keyboardShortcut("z", modifiers: [.control, .command])
        }
        CommandMenu(L("menu.go")) {
            // The pane's own history (SPEC-NAVEGACAO §1.4).
            Button(L("nav.back")) { appState.navBack() }
                .keyboardShortcut("[", modifiers: [.command])
            Button(L("nav.forward")) { appState.navForward() }
                .keyboardShortcut("]", modifiers: [.command])
            Divider()
            Button(L("menu.palette")) { appState.openPalette() }
                .keyboardShortcut("k", modifiers: [.command])
            Button(L("menu.open_note")) { appState.openPalette() }
            Divider()
            Button(appState.isEditing ? L("menu.read_mode") : L("menu.edit_mode")) { appState.toggleEditing() }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(appState.openBook == nil)
            Button(L("menu.live")) { appState.setNoteViewMode(.live) }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(!appState.isNoteOpen)
            Button(L("menu.source")) { appState.setNoteViewMode(.source) }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!appState.isNoteOpen)
            Button(appState.splitPreviewShown ? L("menu.hide_split_preview") : L("menu.show_split_preview")) { appState.toggleSplitPreview() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!appState.isNoteOpen)
            Button(L("menu.back_to_explorer")) { appState.closeNote() }
                .disabled(!appState.isNoteOpen)
            Divider()
            Button(L("menu.shortcuts")) { appState.showHelp.toggle() }
                .keyboardShortcut("/", modifiers: [.command])
        }
        // SPEC-LIVROS §5: ⌃⌘1–9 switch books in switcher order (⌃1–9
        // and g1–g9 also work in the explorer).
        CommandMenu(L("menu.book")) {
            let shortcutBooks = appState.books.shortcutBooks
            ForEach(Array(shortcutBooks.enumerated()), id: \.element.id) { index, book in
                Button(book.name) { appState.selectBook(number: index + 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.control, .command])
            }
            if !shortcutBooks.isEmpty { Divider() }
            Button(L("menu.switch_book")) { appState.query(paletteFor: .books) }
                .keyboardShortcut("0", modifiers: [.control, .command])
            Button(L("menu.book_settings")) { appState.showBookSettings = true }
                .keyboardShortcut(",", modifiers: [.command, .option])
                .disabled(appState.openBook == nil)
            Divider()
            Button(L("menu.new_book")) { appState.showNewBook = true }
            Button(L("menu.link_folder")) { appState.showLinkFolder = true }
            Button(L("menu.manage_books")) { appState.showManageBooks = true }
            Button(L("menu.link_server")) { appState.linkServerBook = appState.openBook }
                .disabled(appState.openBook?.kind != .local)
            Divider()
            Button(L("menu.add_server")) { appState.showAddServer = true }
        }
    }
}
#endif
