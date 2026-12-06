import SwiftUI
import SwiftData
import LumiKit
import LumiUI

@main
struct LumiApp: App {
    @State private var appState = AppState()

    /// Map preferences.themeMode + the active theme into a SwiftUI
    /// preferredColorScheme. `auto` returns nil (system follows). `dark` /
    /// `light` force the scheme regardless of theme palette so users can
    /// pin the OS chrome (window controls, segmented controls) independent
    /// of which color palette they picked.
    private var preferredScheme: ColorScheme? {
        switch appState.preferences.themeMode {
        case .auto: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    static let sharedContainer: ModelContainer = {
        do {
            return try VaultModelContainer.make()
        } catch {
            fatalError("Failed to create vault model container: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .environment(\.theme, appState.theme.tokens)
                .environment(\.markdownHrStyle, appState.preferences.hrStyle)
                // Dates, numbers and plurals follow the "Idioma / Language"
                // setting (L10n); reading it here keeps the scene live.
                .environment(\.locale, L10n.locale)
                // "Mostrar ícones de sites nos links" (off → globe).
                .onChange(of: appState.preferences.showLinkFavicons, initial: true) { _, on in
                    FaviconCenter.shared.enabled = on
                }
                .preferredColorScheme(preferredScheme)
                .tint(appState.theme.tokens.primary)
                // lumi://open… (SPEC-PARTE2 §8): handled by this window,
                // never by a new one.
                .onOpenURL { appState.handleOpenURL($0) }
                .handlesExternalEvents(preferring: ["lumi"], allowing: ["lumi"])
        }
        .handlesExternalEvents(matching: ["lumi"])
        .modelContainer(Self.sharedContainer)
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1200, height: 760)
        .commands {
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
                Button(L("menu.palette")) { appState.openPalette() }
                    .keyboardShortcut("k", modifiers: [.command])
                Button(L("menu.open_note")) { appState.openPalette() }
                    .keyboardShortcut("o", modifiers: [.command])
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
        #endif
    }

}
