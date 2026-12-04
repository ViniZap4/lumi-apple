import Foundation
import Testing
@testable import LumiKit

/// Shell copy in English (legend, palette-facing labels, panes, links,
/// suggestions) and the pt-BR plural forms.
@Suite struct ShellEnglishTests {
    private func en<T>(_ body: () -> T) -> T { L10n.$override.withValue(.en) { body() } }

    @Test func legendLabelsTranslateKeysStay() {
        let pt = CommandLegend.items(.insert, extras: .init(escapeSequences: ["jj"]))
        let eng = en { CommandLegend.items(.insert, extras: .init(escapeSequences: ["jj"])) }
        #expect(pt.map(\.keys) == eng.map(\.keys))
        #expect(eng.first?.label == "normal")
        #expect(eng.contains { $0.label == "delete word" })
        #expect(pt.contains { $0.label == "apagar palavra" })
        #expect(en { CommandLegend.shellItems(.home) }.first?.label == "explorer")
        #expect(CommandLegend.shellItems(.home).first?.label == "explorador")
        #expect(en { CommandLegend.booksItems }.map(\.keys) == CommandLegend.booksItems.map(\.keys))
        #expect(en { CommandLegend.describeRhs(":w<CR>") } == "save")
        #expect(CommandLegend.describeRhs(":w<CR>") == "salvar")
    }

    @Test func legendCountsAndPlurals() {
        var p = VimPendingInfo()
        p.count = 1
        let one = en { CommandLegend.pendingItems(p, extras: .init()) } ?? []
        #expect(one.contains { $0.label == "1 line" })
        p.count = 3
        #expect((en { CommandLegend.pendingItems(p, extras: .init()) } ?? []).contains { $0.label == "3 lines" })
        #expect((CommandLegend.pendingItems(p, extras: .init()) ?? []).contains { $0.label == "3 linhas" })
    }

    @Test func viewModesAndPanes() {
        #expect(en { NoteViewMode.reading.label } == "Reading")
        #expect(NoteViewMode.reading.label == "Leitura")
        #expect(en { NoteViewMode.board.label } == "Edit")
        #expect(en { PaneID.sidebar.label } == "books")
        #expect(en { PaneDropZone.right.label } == "Open right")
        #expect(PaneDropZone.right.label == "Abrir à direita")
    }

    @Test func hoverUpdatedLabel() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(en { HoverPreview.updatedLabel(now.addingTimeInterval(-10), now: now) } == "just now")
        #expect(en { HoverPreview.updatedLabel(now.addingTimeInterval(-300), now: now) } == "5 min ago")
        #expect(en { HoverPreview.updatedLabel(now.addingTimeInterval(-86_400), now: now) } == "1 day ago")
        #expect(en { HoverPreview.updatedLabel(now.addingTimeInterval(-86_400 * 3), now: now) } == "3 days ago")
        #expect(HoverPreview.updatedLabel(now.addingTimeInterval(-86_400), now: now) == "há 1 dia")
    }

    @Test func linksAndFileErrors() {
        #expect(en { LinkRouting.ambiguityNotice(count: 2) } == "Ambiguous: 2 notes with this name — convert to an explicit link")
        #expect(en { LinkFormat.wiki.label } == "Wikilink — Obsidian style")
        #expect(en { FileOperations.Error.emptyName.errorDescription } == "Name cannot be empty.")
        #expect(FileOperations.Error.emptyName.errorDescription == "O nome não pode ficar vazio.")
    }

    @Test func suggestionLabels() {
        #expect(en { SuggestProviders.snippetList.first?.label } == "Table")
        #expect(SuggestProviders.snippetList.first?.label == "Tabela")
        #expect(en { SuggestProviders.snippetList.map(\.keyword) } == SuggestProviders.snippetList.map(\.keyword))
        #expect(en { SuggestProviders.callouts.first?.label } == "Note")
        #expect(en { SuggestOpeners.name(.delimiter, "**") } == "bold")
    }

    @Test func portugueseZeroReadsPlural() {
        #expect(L("explorer.notes_count", 0) == "0 notas")
        #expect(L("explorer.notes_count", 1) == "1 nota")
        #expect(L("shell.status.words", 0) == "0 palavras")
        #expect(L10n.tr("explorer.notes_count", [0], language: .en) == "0 notes")
        #expect(L10n.tr("explorer.notes_count", [1], language: .en) == "1 note")
    }
}
