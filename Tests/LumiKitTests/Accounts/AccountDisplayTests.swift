import Testing
@testable import LumiKit

/// Sign-out copy names the account as `@user`, plus the host only when
/// two accounts share the username (SPEC-LIVROS §8.1, 2026-12-11).
@Suite("AccountKey.display")
struct AccountDisplayTests {
    let keys = [
        AccountKey(serverURL: "https://lumi.work.com", username: "vini"),
        AccountKey(serverURL: "https://notes.home.net", username: "Vini"),
        AccountKey(serverURL: "https://lumi.work.com", username: "ana"),
    ]

    @Test("unique username: @user")
    func unique() {
        #expect(keys[2].display(among: keys) == "@ana")
    }

    @Test("shared username: @user (host)")
    func shared() {
        #expect(keys[0].display(among: keys) == "@vini (lumi.work.com)")
        #expect(keys[1].display(among: keys) == "@Vini (notes.home.net)")
    }

    @Test("copy reads Sair de @user")
    func copy() {
        L10n.$override.withValue(.ptBR) {
            #expect(L("palette.cmd.sign_out", "@vini") == "Sair de @vini")
            #expect(L("palette.cmd.sign_out_mac", "@vini") == "Sair de @vini neste Mac")
            #expect(L("palette.cmd.remove_account", "@vini") == "Remover @vini deste Mac")
        }
        L10n.$override.withValue(.en) {
            #expect(L("palette.cmd.sign_out", "@vini") == "Sign out of @vini")
            #expect(L("palette.cmd.sign_out_mac_scope") == "app and Terminal")
        }
    }
}
