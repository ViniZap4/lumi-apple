import Foundation
import Testing
@testable import LumiKit

/// A copy stays in the book it is from, whatever is opened meanwhile.
@MainActor
@Suite("Copy of a note: always in its own book")
struct NoteCopyTests {
    let host = "y-\(UUID().uuidString.prefix(8).lowercased()).test"
    let vault = UUID(), other = UUID()
    var client: LumiAPIClient { QueueServer.client(AccountKey(serverURL: "https://" + host, username: "ana")) }

    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = false
        func release() { lock.withLock { open = true } }
        func wait() {
            let end = Date().addingTimeInterval(10)
            while !lock.withLock({ open }), Date() < end { usleep(1000) }
        }
    }

    /// The answer to a request whose path ends in `held` waits for the gate.
    func serve(held: String, _ gate: Gate) {
        let vault = vault.uuidString.lowercased()
        QueueServer.answer(host) { q in
            if q.path.hasSuffix(held) { gate.wait() }
            if q.path.hasSuffix("/content") {
                return .success((200, #"{"id":"n","vault_id":"\#(vault)","path":"Fechada/n.md","body":"SEGREDO\n","frontmatter":{"id":"n"}}"#))
            }
            if q.path.hasSuffix("/ops") {
                return .success((200, #"{"results":[{"ok":true,"op":"note.create","result":{"path":"Fechada/n-copy.md"},"steps":[{"id":"n2","create":true}]}]}"#))
            }
            return .success((200, "[]"))
        }
    }

    @Test("another book opened during the copy: every request names the first one, and the other's list does not change", arguments: ["/content", "/ops"])
    func changedDuring(held: String) async throws {
        let gate = Gate(), store = RemoteVaultsStore(client: client)
        serve(held: held, gate)
        await store.selectVault(vault)
        let copy = Task { try await store.copyNote("n", of: vault, title: "n copy", into: "Fechada") }
        try await waitFor { QueueServer.asked(host).contains { $0.path.hasSuffix(held) } }
        let change = Task { await store.selectVault(other) }
        try await waitFor { store.selectedVaultID == other }
        gate.release()
        let result = try await copy.value
        await change.value
        if held == "/ops" {
            guard case let .copied(made, unread) = result else { Issue.record("not copied"); return }
            #expect(made.id == "n2" && made.vaultID == vault && !unread)
        } else {
            #expect(result == .otherBook)
        }
        let first = "/api/vaults/" + vault.uuidString.lowercased()
        let writes = QueueServer.asked(host).filter { $0.path.hasSuffix("/ops") || $0.body.contains("SEGREDO") }
        #expect(writes.map(\.path) == (held == "/ops" ? [first + "/ops"] : []))
        #expect(!store.notes.contains { $0.id == "n2" })
    }

    @Test("pasted in another book: refused, with no request")
    func otherBook() async throws {
        let gate = Gate(), store = RemoteVaultsStore(client: client)
        gate.release()
        serve(held: "/content", gate)
        await store.selectVault(other)
        let before = QueueServer.asked(host).count
        let result = try await store.copyNote("n", of: vault, title: "n copy", into: "")
        #expect(result == .otherBook)
        #expect(QueueServer.asked(host).count == before)
    }
}
