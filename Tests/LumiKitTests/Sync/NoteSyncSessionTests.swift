import Testing
import Foundation
@testable import LumiKit

#if canImport(YSwift)

// MARK: - Fake server

/// In-memory stand-in for the Go server's `wsync` room: a server replica
/// plus the y-websocket handshake (Step1 first on join, Step2 replies,
/// fan-out of updates and awareness to the *other* subscribers).
@MainActor
final class FakeRoom {
    let doc: LumiCRDT
    private(set) var clients: [FakeTransport] = []
    /// Every frame any client sent, decoded, for assertions.
    private(set) var received: [YProtocol.ParsedMessage] = []

    init(text: String) {
        doc = Replica.server(text)
    }

    func join(_ t: FakeTransport) {
        clients.append(t)
        t.push(.opened)
        t.push(.message(YProtocol.encodeSyncStep1(stateVector: doc.stateVector())))
    }

    func leave(_ t: FakeTransport) {
        clients.removeAll { $0 === t }
    }

    func handle(_ frame: Data, from t: FakeTransport) {
        guard let msg = try? YProtocol.decode(frame) else { return }
        received.append(msg)
        switch (msg.type, msg.syncSub) {
        case (YProtocol.messageSync, YProtocol.syncStep1):
            if let diff = try? doc.encodeDiff(againstStateVector: msg.body) {
                t.push(.message(YProtocol.encodeSyncStep2(update: diff)))
            }
        case (YProtocol.messageSync, YProtocol.syncStep2), (YProtocol.messageSync, YProtocol.syncUpdate):
            try? doc.applyRemote(update: msg.body)
            broadcast(YProtocol.encodeSyncUpdate(update: msg.body), except: t)
        case (YProtocol.messageAwareness, _):
            broadcast(frame, except: t)
        default:
            break
        }
    }

    /// A server-side edit (e.g. another client / fs-watcher) fanned out.
    func serverEdit(_ edits: [TextEdit]) {
        let u = doc.applyLocal(edits).update
        broadcast(YProtocol.encodeSyncUpdate(update: u), except: nil)
    }

    /// A peer's raw update (e.g. a Yjs client) merged and fanned out.
    func serverUpdate(_ update: Data) {
        _ = try? doc.applyRemote(update: update)
        broadcast(YProtocol.encodeSyncUpdate(update: update), except: nil)
    }

    private func broadcast(_ frame: Data, except: FakeTransport?) {
        for c in clients where c !== except { c.push(.message(frame)) }
    }

    func updatesReceived() -> Int {
        received.filter { $0.type == YProtocol.messageSync && $0.syncSub == YProtocol.syncUpdate }.count
    }
}

/// Client end of a fake socket. `send` is always called on the main
/// actor by the session.
final class FakeTransport: SyncTransport, @unchecked Sendable {
    let events: AsyncStream<TransportEvent>
    private let continuation: AsyncStream<TransportEvent>.Continuation
    weak var room: FakeRoom?
    private(set) var closed = false
    let crdtEpoch: String?
    let usedTicket: Bool
    /// Code passed to `close(code:reason:)` (client-side close).
    private(set) var clientCloseCode: Int?

    init(room: FakeRoom?, crdtEpoch: String? = nil, usedTicket: Bool = false) {
        var c: AsyncStream<TransportEvent>.Continuation!
        events = AsyncStream { c = $0 }
        continuation = c
        self.room = room
        self.crdtEpoch = crdtEpoch
        self.usedTicket = usedTicket
    }

    func push(_ e: TransportEvent) { continuation.yield(e) }

    func send(_ frame: Data) {
        MainActor.assumeIsolated {
            guard !closed else { return }
            room?.handle(frame, from: self)
        }
    }

    func close() {
        MainActor.assumeIsolated { drop(code: 1000) }
    }

    func close(code: Int, reason: String?) {
        clientCloseCode = code
        MainActor.assumeIsolated { drop(code: code) }
    }

    /// Server-side close (network drop = nil code, or a close code).
    func drop(code: Int?) {
        guard !closed else { return }
        closed = true
        MainActor.assumeIsolated { room?.leave(self) }
        continuation.yield(.closed(code: code, reason: nil))
        continuation.finish()
    }
}

/// Connector whose behaviour each test scripts.
final class FakeConnector: SyncConnector, @unchecked Sendable {
    enum Mode { case join, closeBeforeOpen(Int?), openThenClose(Int?), fail(SyncConnectError) }
    var room: FakeRoom
    var modes: [Mode] = []
    var probe: AuthProbeResult = .unknown
    /// Network down: every connect fails transiently (lineage probe too).
    var offline = false
    var lineage: NoteLineageProbe = .unsupported
    /// `crdt_epoch` of the ws-ticket each connection is dialled with
    /// (nil = pre-epoch server). Setting it also marks ticket auth.
    var ticketEpoch: String?
    var usesTicket = false
    private(set) var lineageProbes = 0
    private(set) var transports: [FakeTransport] = []
    private(set) var probes = 0

    @MainActor init(room: FakeRoom) { self.room = room }

    private(set) var dialedModes: [SyncMode] = []

    func connect(vaultID: UUID, noteID: String, mode: SyncMode) async throws(SyncConnectError) -> any SyncTransport {
        dialedModes.append(mode)
        return try await connect(vaultID: vaultID, noteID: noteID)
    }

    func connect(vaultID: UUID, noteID: String) async throws(SyncConnectError) -> any SyncTransport {
        if offline { throw .transient("offline") }
        let mode = modes.isEmpty ? .join : modes.removeFirst()
        let epoch = ticketEpoch
        let ticket = usesTicket || epoch != nil
        let t = await MainActor.run { FakeTransport(room: room, crdtEpoch: epoch, usedTicket: ticket) }
        transports.append(t)
        switch mode {
        case .join:
            await MainActor.run { room.join(t) }
        case .closeBeforeOpen(let code):
            await MainActor.run { t.drop(code: code) }
        case .openThenClose(let code):
            await MainActor.run { t.push(.opened); t.drop(code: code) }
        case .fail(let e):
            throw e
        }
        return t
    }

    func probeAuth() async -> AuthProbeResult {
        probes += 1
        return probe
    }

    func noteLineage(vaultID: UUID, noteID: String) async -> NoteLineageProbe {
        lineageProbes += 1
        return offline ? .unavailable("offline") : lineage
    }

    /// `/changes` tombstone reason for a 404 (SPEC-ENTERPRISE §8.8).
    var goneReason: NoteGoneReason = .deleted
    private(set) var goneReasonReads = 0

    /// What the last question was told of the note and of the book.
    private(set) var goneAsked: (seen: Int64?, bookAt: Int64?) = (nil, nil)

    func noteGoneReason(vaultID: UUID, noteID: String, newerThan seen: Int64?, bookAt: Int64?) async -> NoteGoneReason {
        goneReasonReads += 1
        goneAsked = (seen, bookAt)
        return goneReason
    }
}

@MainActor
func eventually(_ timeout: Double = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return condition()
}

@MainActor
func makeSession(_ connector: FakeConnector, note: String = "n1", user: String = "ana", mode: SyncMode = .edit) -> NoteSyncSession {
    let s = NoteSyncSession(
        vaultID: UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")!,
        noteID: note,
        connector: connector,
        user: AwarenessUser(username: user, displayName: user.capitalized),
        mode: mode
    )
    s.backoff = { _ in 0.01 }
    return s
}

/// The attempt numbers that a session asked a delay for.
final class DelayLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int] = []
    var items: [Int] { lock.withLock { all } }
    func note(_ n: Int, _ delay: Double) -> Double { lock.withLock { all.append(n) }; return delay }
}

// MARK: - Tests

extension YrsSerial {
    @Suite("NoteSyncSession — join, live edits, reconnect, fatal closes")
    @MainActor
    struct NoteSyncSessionTests {
        @Test("join empty, read-only until SyncStep2, then live with the server text (V1, V15)")
        func joinThenLive() async throws {
            let room = FakeRoom(text: "hello world")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            #expect(!s.isEditable)
            s.applyLocal(Replica.ins(0, "typed early ")) // V15: no-op
            s.start()
            #expect(s.phase == .connecting)
            #expect(await eventually { s.phase == .live })
            #expect(s.text == "hello world")
            #expect(s.isEditable)
            #expect(!s.emptyAtSync)
            // Nothing local was ever sent as an update; our Step2 to the
            // server's Step1 was the empty update.
            #expect(room.updatesReceived() == 0)
            #expect(room.doc.text == "hello world")
            s.destroy()
        }

        @Test("local edits travel as ranged updates; a concurrent peer edit converges without duplication")
        func concurrentEdits() async throws {
            let room = FakeRoom(text: "hello world")
            let connector = FakeConnector(room: room)
            let a = makeSession(connector, user: "ana")
            let b = makeSession(connector, user: "bia")
            var aChanges: [DocumentChange] = []
            a.changeHandler = { aChanges.append($0) }
            a.start(); b.start()
            #expect(await eventually { a.phase == .live && b.phase == .live })

            // Concurrent: both edit before seeing each other.
            a.applyLocal(Replica.ins(5, " brave"))
            b.applyLocal(Replica.ins(11, "!"))
            #expect(await eventually { a.text == b.text && room.doc.text == a.text && a.text.count == 18 })
            #expect(a.text == "hello brave world!")
            #expect(aChanges.contains(.remote([TextEdit(location: 17, length: 0, replacement: "!")])))
            // No duplication anywhere (V2/V8 guard).
            #expect(room.doc.text.components(separatedBy: "hello").count == 2)
            a.destroy(); b.destroy()
        }

        @Test("a drop keeps the replica; offline edits and server edits merge on reconnect (V11)")
        func reconnectKeepsDoc() async throws {
            let room = FakeRoom(text: "hello world")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.phase == .live })
            connector.modes = [.closeBeforeOpen(nil)] // first retry fails too
            connector.transports.last?.drop(code: nil)
            #expect(await eventually { s.phase == .offline })
            #expect(s.isEditable) // still editable offline (§2.2.6)
            s.applyLocal(Replica.ins(11, "?"))
            #expect(s.hasPendingLocalChanges)
            room.serverEdit(Replica.ins(0, "> "))
            #expect(await eventually { s.phase == .live })
            #expect(await eventually { s.text == "> hello world?" && room.doc.text == "> hello world?" })
            #expect(!s.hasPendingLocalChanges)
            #expect(connector.transports.count == 3)
            s.destroy()
        }

        @Test("1008 (per-user socket cap) is not final: a calm notice, a long backoff, then it joins")
        func policyCloseRetries() async throws {
            let room = FakeRoom(text: "x")
            let connector = FakeConnector(room: room)
            connector.modes = [.closeBeforeOpen(1008)]
            let s = makeSession(connector)
            s.policyBackoff = { n in n == 1 ? 0.05 : 999 }
            s.backoff = { _ in 30 }
            s.start()
            #expect(await eventually { s.connectionNotice?.contains("Muitas conexões") == true })
            #expect(s.termination == nil)
            #expect(await eventually { s.phase == .live })
            #expect(connector.transports.count == 2)
            #expect(s.connectionNotice == nil)
            s.destroy()
        }

        @Test("M2: a server that accepts and closes is asked more and more slowly; an answered probe starts over")
        func acceptsAndCloses() async throws {
            let connector = FakeConnector(room: FakeRoom(text: "x"))
            connector.modes = Array(repeating: .openThenClose(nil), count: 4)
            let s = makeSession(connector), log = DelayLog()
            s.backoff = { log.note($0, 0.005) }
            s.probeDelay = 0.005
            s.start()
            #expect(await eventually { s.phase == .live })
            // The first connection counts as one.
            #expect(log.items == [2, 3, 4, 5])
            s.applyLocal(Replica.ins(0, "a"))
            #expect(await eventually { !s.hasPendingLocalChanges })
            connector.transports.last?.drop(code: nil)
            #expect(await eventually { log.items.count == 5 })
            #expect(log.items.last == 1)
            s.destroy()
        }

        @Test("M2: refused frames (1011, 1009) wait on the slow curve, also after a probe was answered; ten seconds open start it over", arguments: [1011, 1009])
        func refusedFrames(code: Int) async throws {
            let connector = FakeConnector(room: FakeRoom(text: "x"))
            connector.modes = Array(repeating: .openThenClose(code), count: 3)
            let s = makeSession(connector), log = DelayLog()
            s.backoff = { _ in 30 }
            s.slowBackoff = { log.note($0, 0.005) }
            s.probeDelay = 0.005
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(log.items == [1, 2, 3])
            let refused = L("sync.notice.refused")
            #expect(s.connectionNotice == refused, "it does not come and go with each connection")
            s.applyLocal(Replica.ins(0, "a"))
            #expect(await eventually { !s.hasPendingLocalChanges })
            s.settleDelay = 0.01
            connector.transports.last?.drop(code: code)
            #expect(await eventually { log.items.count == 4 })
            #expect(log.items.last == 4)
            #expect(s.termination == nil && s.connectionNotice == refused)
            #expect(await eventually { s.phase == .live && connector.transports.count == 5 && s.connectionNotice == nil })
            connector.transports.last?.drop(code: code)
            #expect(await eventually { log.items.count == 5 })
            #expect(log.items.last == 1)
            s.destroy()
        }

        @Test("N8: ten seconds open do not forget the refusals while a probe has no answer")
        func refusedAndUnanswered() async throws {
            let room = FakeRoom(text: "x"), connector = FakeConnector(room: room)
            connector.modes = Array(repeating: .openThenClose(1011), count: 2)
            let s = makeSession(connector), log = DelayLog()
            s.slowBackoff = { log.note($0, 0.005) }
            s.probeDelay = 0.005
            s.settleDelay = 0.15
            s.start()
            #expect(await eventually { s.phase == .live })
            try #require(connector.transports.last).room = nil
            s.applyLocal(Replica.ins(0, "a"))
            try? await Task.sleep(nanoseconds: 350_000_000)
            #expect(s.connectionNotice == L("sync.notice.refused"))
            connector.transports.last?.drop(code: 1011)
            #expect(await eventually { log.items.count == 3 })
            #expect(log.items == [1, 2, 3])
            s.destroy()
        }

        @Test("M2: the slow curve: 1 s, doubling, to 45 s")
        func slowCurve() {
            #expect([0, 1, 2, 3, 6, 7, 500].map { SyncBackoff.slow(attempt: $0, jitter: 0) } == [1, 1, 2, 4, 32, 45, 45])
        }

        @Test("M3: a probe with no answer for 15 s: a new connection, and the edit gets there")
        func deadLine() async throws {
            let room = FakeRoom(text: "x")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            s.probeDelay = 0.005
            s.start()
            #expect(await eventually { s.phase == .live })
            // The socket says that it is open, and nothing comes through it.
            try #require(connector.transports.last).room = nil
            s.applyLocal(Replica.ins(0, "a"))
            try? await Task.sleep(nanoseconds: 80_000_000)
            s.tick(now: Date().addingTimeInterval(14))
            try? await Task.sleep(nanoseconds: 60_000_000)
            #expect(connector.transports.count == 1 && s.hasPendingLocalChanges)
            s.tick(now: Date().addingTimeInterval(16))
            #expect(await eventually { connector.transports.count == 2 && !s.hasPendingLocalChanges })
            #expect(room.doc.text == "ax" && s.termination == nil)
            s.destroy()
        }

        @Test("the server keepalive (an empty awareness update [1,1,0]) is ignored")
        func keepaliveFrame() throws {
            let msg = try YProtocol.decode(Data([1, 1, 0]))
            #expect(msg.type == YProtocol.messageAwareness)
            var a = AwarenessState(clientID: 7)
            let r = a.apply(msg.body)
            #expect(!r.changed && r.reply == nil)
        }

        @Test("fatal close codes stop reconnecting: 4401 unauthorized, 4403 forbidden, 4404 not found")
        func fatalCloses() async throws {
            for (code, expected) in [(4401, SessionTermination.unauthorized), (4403, .forbidden), (4404, .notFound)] {
                let room = FakeRoom(text: "x")
                let connector = FakeConnector(room: room)
                connector.modes = [.closeBeforeOpen(code)]
                let s = makeSession(connector)
                var unauthorized = false
                s.onUnauthorized = { unauthorized = true }
                s.start()
                #expect(await eventually { s.termination == expected })
                try? await Task.sleep(nanoseconds: 30_000_000)
                #expect(connector.transports.count == 1)
                #expect(unauthorized == (expected == .unauthorized))
                #expect(!s.isEditable)
            }
        }

        @Test("live session reconnecting into a recreated note (new ticket epoch): lineageChanged, 4409")
        func reconnectIntoNewEpoch() async throws {
            let room = FakeRoom(text: "hello")
            let connector = FakeConnector(room: room)
            connector.ticketEpoch = "e1"
            let s = makeSession(connector)
            s.backoff = { _ in 0.01 }
            var reported: ReplicaConflict?
            s.onReplicaConflict = { reported = $0 }
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(s.crdtEpoch == "e1")
            connector.ticketEpoch = "e2"
            connector.transports.last?.drop(code: nil)
            #expect(await eventually { s.termination == .lineageChanged })
            #expect(connector.transports.last?.clientCloseCode == ReplicaLineage.closeLineageChanged)
            #expect(reported?.reason == .lineageChanged)
            #expect(!s.isEditable)
        }

        @Test("4401 on a ticket connection re-mints once (stale ticket); a second 4401 is fatal")
        func staleTicketRetry() async throws {
            let room = FakeRoom(text: "x")
            let connector = FakeConnector(room: room)
            connector.usesTicket = true
            connector.modes = [.closeBeforeOpen(4401), .join]
            let s = makeSession(connector)
            s.backoff = { _ in 0.01 }
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(s.termination == nil)
            #expect(connector.transports.count == 2)
            s.destroy()

            let c2 = FakeConnector(room: room)
            c2.usesTicket = true
            c2.modes = [.closeBeforeOpen(4401), .closeBeforeOpen(4401)]
            let s2 = makeSession(c2)
            s2.backoff = { _ in 0.01 }
            s2.start()
            #expect(await eventually { s2.termination == .unauthorized })
            #expect(c2.transports.count == 2)
        }

        @Test("two never-opened attempts probe auth; a 401 probe terminates as unauthorized")
        func probeAfterFailures() async throws {
            let room = FakeRoom(text: "x")
            let connector = FakeConnector(room: room)
            connector.modes = [.closeBeforeOpen(nil), .closeBeforeOpen(nil), .closeBeforeOpen(nil)]
            connector.probe = .unauthorized
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.termination == .unauthorized })
            #expect(connector.probes == 1)
            #expect(connector.transports.count == 2)
        }

        @Test("ticket endpoint 401 is terminal; transient connect errors retry")
        func connectErrors() async throws {
            let room = FakeRoom(text: "abc")
            let connector = FakeConnector(room: room)
            connector.modes = [.fail(.transient("offline")), .join]
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.phase == .live })
            s.destroy()

            let c2 = FakeConnector(room: room)
            c2.modes = [.fail(.unauthorized)]
            let s2 = makeSession(c2)
            s2.start()
            #expect(await eventually { s2.termination == .unauthorized })
        }

        @Test("awareness: standard frames on join, peers visible both ways, leave on destroy")
        func awarenessFlow() async throws {
            let room = FakeRoom(text: "hi")
            let connector = FakeConnector(room: room)
            let a = makeSession(connector, user: "ana")
            let b = makeSession(connector, user: "bia")
            a.start()
            #expect(await eventually { a.phase == .live })
            b.start()
            #expect(await eventually { a.peers.map(\.name) == ["Bia"] })
            // a learns about b from b's join frame; b learns about a when
            // a renews (tick) — y-protocols peers converge within 15 s.
            a.tick(now: Date().addingTimeInterval(20))
            #expect(await eventually { b.peers.map(\.name) == ["Ana"] })
            // Every awareness body the server saw decodes as y-protocols.
            let bodies = room.received.filter { $0.type == YProtocol.messageAwareness }.map(\.body)
            #expect(!bodies.isEmpty)
            #expect(bodies.allSatisfy { (try? AwarenessCodec.decode($0)) != nil })
            b.destroy()
            #expect(await eventually { a.peers.isEmpty })
            a.destroy()
        }

        @Test("remote cursors: a peer's awareness caret resolves, snaps on local typing, glides on remote edits")
        func remoteCursors() async throws {
            let room = FakeRoom(text: "hello world")
            let id = try firstStructID(room.doc.encodeStateAsUpdate())
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            var updates: [RemoteCursorUpdate] = []
            let token = s.observeRemoteCursors { updates.append($0) }
            s.start()
            #expect(await eventually { s.phase == .live })
            func rel(_ off: UInt64) -> String {
                #"{"type":null,"tname":"content","item":{"client":\#(id.client),"clock":\#(id.clock + off)},"assoc":0}"#
            }
            let state = ##"{"user":{"name":"Maya","color":"#f7768e","colorLight":"#f7768e33"},"cursor":{"anchor":\##(rel(0)),"head":\##(rel(5))}}"##
            let frame = YProtocol.encodeAwareness(AwarenessCodec.encode([AwarenessEntry(clientID: 77, clock: 1, stateJSON: state)]))
            connector.transports[0].push(.message(frame))
            #expect(await eventually { updates.last?.cursors.first?.head == 5 })
            let first = try #require(updates.last)
            #expect(first.moved == [77])
            #expect(first.cursors.first?.selection == NSRange(location: 0, length: 5))
            #expect(first.cursors.first?.colorLight == "#f7768e33")
            #expect(s.peers.map(\.name) == ["Maya"])
            // Local typing before the caret: shifted, not "moved" (no glide).
            s.applyLocal(Replica.ins(0, ">> "))
            #expect(updates.last?.cursors.first?.anchor == 3)
            #expect(updates.last?.cursors.first?.head == 8)
            #expect(updates.last?.moved.isEmpty == true)
            // A third party's edit re-resolves (moved → glide).
            room.serverEdit(Replica.ins(0, "#"))
            #expect(await eventually { updates.last?.cursors.first?.head == 9 })
            #expect(updates.last?.moved == [77])
            // The peer leaves: its caret goes.
            let leave = YProtocol.encodeAwareness(AwarenessCodec.encode([AwarenessEntry(clientID: 77, clock: 2, stateJSON: nil)]))
            connector.transports[0].push(.message(leave))
            #expect(await eventually { updates.last?.cursors.isEmpty == true })
            s.destroy()
            withExtendedLifetime(token) {}
        }

        @Test("read mode (M2): read ticket, live updates, never sends document state, 4403 terminal, 1012 rebuild resyncs")
        func readMode() async throws {
            let room = FakeRoom(text: "hello")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector, mode: .read)
            var changes: [DocumentChange] = []
            s.changeHandler = { changes.append($0) }
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(connector.dialedModes == [.read])
            #expect(s.text == "hello")
            #expect(!s.isEditable)
            s.applyLocal(Replica.ins(0, "x"))
            #expect(!s.initialiseFromFile("x"))
            #expect(s.text == "hello")
            // Live: a peer's edit arrives.
            room.serverEdit(Replica.ins(5, " world"))
            #expect(await eventually { s.text == "hello world" })
            // Nothing document-changing (no Step2, no update) ever left.
            let sent = room.received.filter { $0.type == YProtocol.messageSync && $0.syncSub != YProtocol.syncStep1 }
            #expect(sent.isEmpty)
            // 1012 mirror_rebuild: reconnect, rejoin empty, resync once.
            connector.transports[0].drop(code: 1012)
            #expect(await eventually { connector.transports.count == 2 && s.phase == .live })
            #expect(await eventually { changes.contains(.resync("hello world")) })
            #expect(s.text == "hello world")
            #expect(s.termination == nil)
            // 4403 read_only: terminal, no reconnect loop.
            connector.transports[1].drop(code: 4403)
            #expect(await eventually { s.termination == .forbidden })
            try await Task.sleep(nanoseconds: 80_000_000)
            #expect(connector.transports.count == 2)
            s.destroy()
        }

        @Test("an empty synced replica is flagged; Load file contents seeds it once, explicitly (§2.2.5)")
        func legacyEmpty() async throws {
            let room = FakeRoom(text: "")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(s.emptyAtSync)
            #expect(s.initialiseFromFile("# from disk"))
            #expect(!s.initialiseFromFile("# again"))
            #expect(await eventually { room.doc.text == "# from disk" })
            s.destroy()
        }

        @Test("a peer filling the legacy-empty doc clears emptyAtSync (no second Load file contents)")
        func emptyAtSyncClears() async throws {
            let room = FakeRoom(text: "")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.phase == .live })
            #expect(s.emptyAtSync)
            room.serverEdit(Replica.ins(0, "{\"nodes\":[]}"))
            #expect(await eventually { s.text == "{\"nodes\":[]}" })
            #expect(!s.emptyAtSync)
            #expect(!s.initialiseFromFile("{\"nodes\":[]}"))
            #expect(s.text == "{\"nodes\":[]}")
            s.destroy()
        }

        @Test("pull-to-refresh merges the snapshot state into the kept replica (V8)")
        func refreshMerges() async throws {
            let room = FakeRoom(text: "hello world")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            s.start()
            #expect(await eventually { s.phase == .live })
            s.applyLocal(Replica.ins(11, "!"))
            s.mergeSnapshotState(room.doc.encodeStateAsUpdate())
            #expect(s.text == "hello world!")
            s.destroy()
        }

        @Test("undo/redo go through the replica and reach the server")
        func undoRedo() async throws {
            let room = FakeRoom(text: "hello")
            let connector = FakeConnector(room: room)
            let s = makeSession(connector)
            var changes: [DocumentChange] = []
            s.changeHandler = { changes.append($0) }
            s.start()
            #expect(await eventually { s.phase == .live })
            s.breakUndoGroup()
            s.applyLocal(Replica.ins(5, " world"))
            s.breakUndoGroup()
            #expect(s.undo())
            #expect(changes.last == .undo([TextEdit(location: 5, length: 6, replacement: "")]))
            #expect(await eventually { room.doc.text == "hello" })
            #expect(s.redo())
            #expect(await eventually { room.doc.text == "hello world" })
            s.destroy()
        }
    }

    @Suite("RemoteVaultsStore — one session per open note")
    @MainActor
    struct StoreSessionTests {
        @Test("V16: switching notes mid-sync destroys the first session; the second starts empty")
        func switchNotes() async throws {
            let room = FakeRoom(text: "note one")
            let connector = FakeConnector(room: room)
            let store = RemoteVaultsStore(client: LumiAPIClient())
            store.makeConnector = { _ in connector }
            let vault = UUID()
            store.openLiveSession(vaultID: vault, noteID: "n1", user: nil)
            let first = try #require(store.openSession)
            store.openLiveSession(vaultID: vault, noteID: "n2", user: nil)
            let second = try #require(store.openSession)
            #expect(first !== second)
            #expect(first.isDestroyed)
            #expect(first.phase == .closed)
            // Re-opening the same note keeps the same replica.
            store.openLiveSession(vaultID: vault, noteID: "n2", user: nil)
            #expect(store.openSession === second)
            #expect(room.doc.text == "note one")
            store.closeOpenNote()
            #expect(store.openSession == nil)
            #expect(second.isDestroyed)
        }
    }
}

// CRDT protocol §15.3: a Yjs peer cuts inside an emoji.
extension YrsSerial.NoteSyncSessionTests {
    @Test("a peer's cut inside an emoji is repaired live and raises one calm notice")
    func surrogateNotice() async throws {
        let (base, cases) = try YrsSerial.SurrogateUpdateTests.fixture()
        let room = FakeRoom(text: "")
        try room.doc.applyRemote(update: base)
        let s = makeSession(FakeConnector(room: room))
        s.start()
        #expect(await eventually { s.phase == .live })
        #expect(s.remoteNotice == nil)
        room.serverUpdate(try #require(cases.first { $0.name == "delete-low-half" }).update)
        #expect(await eventually { s.remoteNotice?.kind == .splitPairRepaired })
        #expect(s.text == "a\u{FFFD}b\u{1F469}\u{200D}\u{1F4BB}c")
        #expect(s.text == room.doc.text)
        #expect(s.remoteNotice?.message.contains("emoji") == true)
        s.destroy()
    }
}
#endif
