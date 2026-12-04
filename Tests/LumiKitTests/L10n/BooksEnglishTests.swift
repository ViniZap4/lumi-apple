import Foundation
import Testing
@testable import LumiKit

/// i18n: books, accounts, sync, federation and error copy in English
/// (the suite's default is pinned to pt-BR).
@Suite struct BooksEnglishTests {
    func en<T>(_ body: () throws -> T) rethrows -> T { try L10n.$override.withValue(.en) { try body() } }

    @Test func syncStatusLabels() {
        en {
            #expect(BookSyncStatus.upToDate.label == "up to date")
            #expect(BookSyncStatus.needsSignIn(reason: "x").label == "sign-in needed")
            #expect(BookSyncStatus.readOnly.label == "read-only")
        }
        #expect(BookSyncStatus.upToDate.label == "atualizado")
        #expect(BookSyncStatus.syncing.label == "sincronizando")
    }

    @Test func serverErrorCodesMapClientSide() {
        en {
            #expect(LumiAPIError.server(status: 409, code: "username_taken", detail: nil).localizedMessage() == "that username is taken")
            #expect(LumiAPIError.unauthorized.localizedMessage() == "session expired — sign in again")
            #expect(LumiAPIError.invalidResponse(status: 502).localizedMessage() == "unexpected server response (HTTP 502)")
            // Unknown codes fall back to the server's detail, then the code.
            #expect(LumiAPIError.server(status: 400, code: "weird", detail: nil).localizedMessage() == "weird")
            #expect(LumiAPIError.server(status: 400, code: "weird", detail: "why").localizedMessage() == "why")
            #expect(LumiAPIError.accountLockedMessage(retryAfter: 540) == "Account locked — try again in 9 min")
            #expect(LumiAPIError.accountLockedMessage(retryAfter: nil) == "Account locked — try again later.")
        }
        #expect(LumiAPIError.server(status: 409, code: "username_taken", detail: nil).localizedMessage() == "esse nome de usuário já está em uso")
        // A screen can be sharper for a code.
        #expect(LumiAPIError.server(status: 403, code: "forbidden", detail: nil).localizedMessage { c, _ in c == "forbidden" ? "x" : nil } == "x")
    }

    @Test func everyKnownCodeHasCopyInBothLanguages() {
        for code in LumiAPIError.knownCodes {
            #expect(L10n.has("errors.code." + code, in: .ptBR), "\(code) pt-BR")
            #expect(L10n.has("errors.code." + code, in: .en), "\(code) en")
        }
    }

    @Test func countsPluralize() {
        en {
            #expect(BooksShelf.notes(1) == "1 note")
            #expect(BooksShelf.notes(3) == "3 notes")
            #expect(BooksShelf.notes(0) == "0 notes")
            #expect(BooksShelf.books(1) == "1 book")
            #expect(BooksShelf.books(12) == "12 books")
        }
        #expect(BooksShelf.notes(1) == "1 nota")
        #expect(BooksShelf.notes(0) == "0 notas")
        #expect(BooksShelf.books(2) == "2 livros")
    }

    @Test func switcherAndShelfCopy() {
        en {
            #expect(BookSwitcher.Action.allCases.map(\.title) == ["New book", "Link a book from a server", "Accounts and servers"])
            #expect(BookSwitcher.localTitle == "This device")
            #expect(BooksShelf.crumbs(level: .books, account: "ana", hasLayer: true).map(\.1) == ["Accounts", "ana", "Books"])
        }
    }

    @Test func reconnectAndOpenURL() {
        let armed = Date(timeIntervalSince1970: 1_000)
        let status = ReconnectStatus(attempt: 2, delaySeconds: 8, scheduledAt: armed)
        en {
            #expect(status.formatHint(now: armed) == "Reconnecting in 8 s…")
            #expect(LumiOpenURL.Failure.unknownBook.description == "that book is not on this device — add it first")
        }
    }

    @Test func federationCopy() {
        en {
            #expect(FederationCopy.relative(Date().addingTimeInterval(-300)) == "5 min ago")
            #expect(PublishPolicy(scope: "all").scopeLabel == "the whole book")
            #expect(FederationCopy.publishConsent(PublishPolicy(scope: "all", index: false))
                .hasPrefix("Publishing makes the whole book readable by anyone"))
        }
        #expect(FederationCopy.relative(Date().addingTimeInterval(-300)) == "há 5 min")
    }

    @Test func attachmentErrors() {
        en { #expect(AttachmentError.tooLarge(maxBytes: 26_214_400).message == "file larger than 25 MB") }
    }
}
