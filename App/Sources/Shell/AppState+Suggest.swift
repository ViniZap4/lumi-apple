import Foundation
import LumiKit

// MARK: - Editor suggestions (SPEC-PARTE2 §13 "Sugestões no editor")

extension AppState {
    /// The suggestion store, wired to the open book on first use.
    var configuredSuggestStore: SuggestIndexStore {
        if suggestStore.source == nil {
            suggestStore.source = { [weak self] in
                self?.suggestSource() ?? SuggestSource(bookID: "", notes: [])
            }
        }
        return suggestStore
    }

    /// What the open book offers, from the stores already in memory: the
    /// explorer's note list (a local scan, or the server listing the feed
    /// keeps fresh), the texts of notes open in panes / live sessions,
    /// the local book root (scanned in the background) or, for a server
    /// book, a REST fetch of the other notes' bodies (background, capped).
    func suggestSource() -> SuggestSource {
        let notes = linkNotes.map { SuggestNote(id: $0.id, path: $0.path, title: $0.title, updatedAt: $0.updatedAt) }
        var texts: [String: String] = [:]
        for key in localDocs.keys {
            if let doc = localDocs.peek(key) { texts[key] = doc.currentText }
        }
        switch explorer.source {
        case let .local(root):
            return SuggestSource(bookID: "local:" + root.path, notes: notes, root: root, texts: texts)
        case let .remote(vault):
            for row in remoteVaultsStore.notes {
                if let s = remoteVaultsStore.pooledSession(vaultID: vault, noteID: row.id), s.hasSynced {
                    texts[row.path.isEmpty ? row.id + ".md" : row.path] = s.text
                }
            }
            var fetch: (@Sendable (SuggestNote) async -> String?)?
            if let key = activeAccountKey, let client = accounts.client(for: key) {
                fetch = { @Sendable note in
                    do {
                        return try await client.getNoteContent(vaultID: vault, noteID: note.id).body
                    } catch {
                        return nil
                    }
                }
            }
            return SuggestSource(bookID: "remote:" + vault.uuidString, notes: notes, texts: texts, fetch: fetch)
        case .none:
            return SuggestSource(bookID: "", notes: notes, texts: texts)
        }
    }
}
