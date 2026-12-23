import Testing
import Foundation
@testable import LumiKit

@Suite("Awareness — y-protocols wire format + state machine")
struct AwarenessTests {
    @Test("encode matches y-protocols encodeAwarenessUpdate byte for byte")
    func wireBytes() {
        // awarenessProtocol.encodeAwarenessUpdate(aw, [1]) with clientID 1,
        // clock 1, state {"a":1}: varUint(1) varUint(1) varUint(1) varString('{"a":1}')
        let one = AwarenessCodec.encode([AwarenessEntry(clientID: 1, clock: 1, stateJSON: #"{"a":1}"#)])
        #expect(Array(one) == [0x01, 0x01, 0x01, 0x07] + Array(#"{"a":1}"#.utf8))
        // Multi-byte varints (clientID 300 → AC 02) and a removal (null).
        let two = AwarenessCodec.encode([
            AwarenessEntry(clientID: 300, clock: 128, stateJSON: nil),
        ])
        #expect(Array(two) == [0x01, 0xAC, 0x02, 0x80, 0x01, 0x04] + Array("null".utf8))
    }

    @Test("decode round-trips and maps JSON null to a removal")
    func roundTrip() throws {
        let entries = [
            AwarenessEntry(clientID: 3_000_000_000, clock: 7, stateJSON: #"{"user":{"name":"Ana"}}"#),
            AwarenessEntry(clientID: 5, clock: 2, stateJSON: nil),
        ]
        #expect(try AwarenessCodec.decode(AwarenessCodec.encode(entries)) == entries)
    }

    @Test("decode rejects trailing garbage and legacy JSON presence")
    func rejects() {
        var bytes = AwarenessCodec.encode([AwarenessEntry(clientID: 1, clock: 1, stateJSON: "{}")])
        bytes.append(0x00)
        #expect(throws: AwarenessCodec.DecodeError.self) { try AwarenessCodec.decode(bytes) }
        #expect(throws: AwarenessCodec.DecodeError.self) { try AwarenessCodec.decode(Data(#"{"client_id":"x"}"#.utf8)) }
    }

    @Test("local state carries the web's user shape and colour")
    func localState() throws {
        var aw = AwarenessState(clientID: 42)
        let update = aw.setLocal(AwarenessUser(username: "vini", displayName: "Vini").stateJSON())
        let entries = try AwarenessCodec.decode(update)
        #expect(entries.count == 1)
        #expect(entries[0].clientID == 42)
        #expect(entries[0].clock == 1)
        let obj = try JSONSerialization.jsonObject(with: Data(entries[0].stateJSON!.utf8)) as! [String: [String: String]]
        #expect(obj["user"]?["name"] == "Vini")
        #expect(obj["user"]?["color"] == AwarenessUser.color(for: "vini"))
        #expect(obj["user"]?["colorLight"] == AwarenessUser.color(for: "vini") + "33")
    }

    @Test("the username and the account id are never sent; the mark is a hash, of this note alone")
    func selfMark() throws {
        let u = AwarenessUser(username: "ana.silva", displayName: "Ana", userID: "u1")
        let mark = try #require(u.selfMark(vaultID: "v1", noteID: "n1"))
        #expect(mark == "3d0d566327df0052", "the protocol's vector")
        #expect(Set([mark, u.selfMark(vaultID: "v1", noteID: "n2"), u.selfMark(vaultID: "v2", noteID: "n1")]).count == 3)
        #expect(AwarenessUser(username: "ana.silva", displayName: "Ana").selfMark(vaultID: "v1", noteID: "n1") == nil)
        let sent = u.stateJSON(selfMark: mark)
        #expect(!sent.contains("ana.silva") && !sent.contains("username") && !sent.contains("u1"))
        #expect(sent.contains(#""self":"3d0d566327df0052""#))
        #expect(!u.stateJSON().contains("self"))
    }

    @Test("the name sent: the display name, else the username, never a whole e-mail address", arguments: [
        ("ana", "Ana", "Ana"), ("ana", "", "ana"), ("ana", "ana", "ana"), ("ana@example.com", " ", "ana"), ("ana@example.com", "ana@example.com", "ana"),
    ])
    func publicName(_ username: String, _ display: String, _ sent: String) {
        #expect(AwarenessUser(username: username, displayName: display).publicName == sent)
    }

    @Test("a peer is not trusted: its username only stands in for a missing name, and what is drawn is cleaned")
    func untrusted() throws {
        func peer(_ user: [String: Any]) throws -> PeerPresence {
            var aw = AwarenessState(clientID: 1)
            let json = String(decoding: try JSONSerialization.data(withJSONObject: ["user": user]), as: UTF8.self)
            _ = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 9, clock: 1, stateJSON: json)]))
            return try #require(aw.peers.first)
        }
        #expect(try peer(["name": "Ana", "username": "outra"]).name == "Ana")
        #expect(try peer(["username": "ana@example.com"]).name == "ana")
        for bad: Any in [5, true, ["a": "b"], ["Ana"], NSNull(), "", "  "] { #expect(try peer(["name": bad]).name == "anonymous") }
        #expect(try peer(["name": 5, "username": ["x": 1], "color": 5, "self": 7]).selfMark == nil)
        #expect(try peer(["name": "\u{202e}\u{200b}"]).name == "anonymous")
        #expect(try peer(["name": "Ana\n\tBia\u{2066}"]).name == "Ana Bia")
        // L4: written differently and drawn the same.
        for u: Unicode.Scalar in ["\u{ad}", "\u{34f}", "\u{115f}", "\u{17b4}", "\u{180e}", "\u{200b}", "\u{200d}", "\u{2060}", "\u{3164}", "\u{fe0f}", "\u{feff}", "\u{ffa0}", "\u{e0041}"] {
            #expect(try peer(["name": "An\(Character(u))a"]).name == "Ana")
            #expect(try peer(["name": String(Character(u))]).name == "anonymous")
        }
        #expect(try peer(["name": "Ana ❤️ 👩‍❤️‍👩"]).name == "Ana ❤️ 👩‍❤️‍👩")
        #expect(try peer(["name": String(repeating: "a", count: 500_000)]).name == String(repeating: "a", count: 80))
        #expect(try peer(["name": String(repeating: "a", count: 79) + "😀b"]).name == String(repeating: "a", count: 79))
        #expect(try peer(["name": " Ana Júlia 👩‍💻 "]).name == "Ana Júlia 👩‍💻")
        #expect(try peer(["name": "Ana", "color": "#9ECE6A33"]).color == "#9ECE6A33")
        for bad in ["red", "#fff", "#9ece6a; x", "#9ece6a\n", ""] { #expect(try peer(["name": "Ana", "color": bad]).color == AwarenessUser.color(for: "Ana")) }
        #expect(try peer(["name": "Ana", "color": ["#9ece6a"]]).color == AwarenessUser.color(for: "Ana"))
    }

    @Test("a peer's cursor: a bad tint is the default one, and no more than 50 are drawn")
    func untrustedCursors() {
        var aw = AwarenessState(clientID: 1)
        let at = #"{"type":null,"tname":"content","item":null,"assoc":0}"#
        let json = ##"{"user":{"name":"Ana","color":"#9ece6a33","colorLight":"url(x)"},"cursor":{"anchor":\##(at),"head":\##(at)}}"##
        _ = aw.apply(AwarenessCodec.encode((2...80).map { AwarenessEntry(clientID: $0, clock: 1, stateJSON: json) }))
        #expect(aw.peerCursors.count == 50 && aw.peerCursors.first?.colorLight == "#9ece6a33")
    }

    @Test("colour hash mirrors the web's pickColor (h*31+c |0, abs, mod 10)")
    func colourHash() {
        // JS: 'a' → 97 % 10 = 7 → '#a9b1d6'; 'ab' → 97*31+98 = 3105 % 10 = 5 → '#f7768e'
        #expect(AwarenessUser.color(for: "a") == "#a9b1d6")
        #expect(AwarenessUser.color(for: "ab") == "#f7768e")
        #expect(AwarenessUser.color(for: "") == "#7aa2f7")
    }

    @Test("apply: newer clocks win, null removes, stale frames are ignored")
    func applySemantics() {
        var aw = AwarenessState(clientID: 1)
        let web = ##"{"user":{"name":"Web","color":"#7aa2f7"}}"##
        var r = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 9, clock: 3, stateJSON: web)]))
        #expect(r.changed)
        #expect(aw.peers == [PeerPresence(clientID: 9, name: "Web", color: "#7aa2f7")])
        r = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 9, clock: 2, stateJSON: #"{"user":{"name":"Old"}}"#)]))
        #expect(!r.changed)
        // Server leave frame: same clock + 1, state null.
        r = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 9, clock: 4, stateJSON: nil)]))
        #expect(r.changed)
        #expect(aw.peers.isEmpty)
    }

    @Test("a leave frame for our own clientID makes us re-announce with a higher clock")
    func ownLeave() throws {
        var aw = AwarenessState(clientID: 7)
        _ = aw.setLocal(#"{"user":{"name":"me"}}"#)
        let r = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 7, clock: 1, stateJSON: nil)]))
        let reply = try #require(r.reply)
        let e = try AwarenessCodec.decode(reply)
        #expect(e[0].clock == 2)
        #expect(e[0].stateJSON != nil)
    }

    @Test("tick renews after 15 s and expires peers silent for 30 s")
    func tick() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var aw = AwarenessState(clientID: 1)
        _ = aw.setLocal("{}", now: t0)
        _ = aw.apply(AwarenessCodec.encode([AwarenessEntry(clientID: 2, clock: 1, stateJSON: #"{"user":{"name":"p"}}"#)]), now: t0)
        var r = aw.tick(now: t0.addingTimeInterval(10))
        #expect(r.renewal == nil && !r.changed)
        r = aw.tick(now: t0.addingTimeInterval(16))
        #expect(r.renewal != nil)
        #expect(aw.clock == 2)
        r = aw.tick(now: t0.addingTimeInterval(31))
        #expect(r.changed)
        #expect(aw.peers.isEmpty)
    }
}
