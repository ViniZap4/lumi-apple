import Testing
import Foundation
@testable import LumiKit

@Suite("Modo zen — hot corner reveal")
struct ZenRevealTests {
    @Test("off: the pointer does nothing, bars and buttons show")
    func off() {
        var z = ZenReveal()
        #expect(z.pointer(x: 10, y: 10) == .none)
        #expect(!z.isRevealed)
        #expect(z.showsBars && z.showsWindowButtons)
    }

    @Test("on: bars gone, buttons hidden until the corner reveals them")
    func reveal() {
        var z = ZenReveal(isOn: true)
        #expect(!z.showsBars && !z.showsWindowButtons)
        #expect(z.pointer(x: 400, y: 300) == .none)
        #expect(z.pointer(x: 20, y: 12) == .reveal)
        #expect(z.isRevealed && z.showsWindowButtons)
        #expect(z.pointer(x: 30, y: 12) == .none, "moving inside keeps it, no new effect")
    }

    @Test("leaving schedules the hide; the timer hides; coming back cancels")
    func hide() {
        var z = ZenReveal(isOn: true)
        z.pointer(x: 5, y: 5)
        #expect(z.pointer(x: 500, y: 500) == .scheduleHide)
        #expect(z.pointer(x: 600, y: 500) == .none, "one timer only")
        #expect(z.isRevealed, "still shown during the 0.6 s grace")
        #expect(z.pointer(x: 5, y: 5) == .cancelHide)
        z.hideTimerFired()
        #expect(z.isRevealed, "a cancelled timer firing late changes nothing")
        z.pointer(x: 500, y: 500)
        z.hideTimerFired()
        #expect(!z.isRevealed && !z.showsWindowButtons)
    }

    @Test("the revealed dock strip keeps the reveal; before reveal it does not count")
    func dock() {
        var z = ZenReveal(isOn: true)
        #expect(z.pointer(x: 200, y: 10, dockMaxX: 320) == .none)
        z.pointer(x: 10, y: 10, dockMaxX: 320)
        #expect(z.pointer(x: 300, y: 10, dockMaxX: 320) == .none)
        #expect(z.isRevealed && !z.hidePending)
        #expect(z.pointer(x: 330, y: 10, dockMaxX: 320) == .scheduleHide)
        #expect(z.pointer(x: 100, y: 41, dockMaxX: 320) == .none, "below the strip: still leaving")
    }

    @Test("leaving the window counts as leaving")
    func leftWindow() {
        var z = ZenReveal(isOn: true)
        z.pointer(x: 1, y: 1)
        #expect(z.pointer(x: nil, y: nil) == .scheduleHide)
    }

    @Test("toggling clears the reveal and any pending hide")
    func toggle() {
        var z = ZenReveal(isOn: true)
        z.pointer(x: 1, y: 1)
        z.pointer(x: 900, y: 900)
        #expect(z.toggle() == .hideNow)
        #expect(!z.isOn && !z.isRevealed && !z.hidePending)
        #expect(z.toggle() == .none)
        #expect(z.isOn && !z.isRevealed)
    }

    @Test("hot corner is 72×40 pt")
    func corner() {
        #expect(ZenReveal.inHotCorner(x: 72, y: 40))
        #expect(!ZenReveal.inHotCorner(x: 73, y: 0))
        #expect(!ZenReveal.inHotCorner(x: 0, y: 41))
        #expect(ZenReveal.hideDelay == 0.6)
        #expect(ZenReveal.reducedDissolve <= 0.1)
    }

    @Test("<leader>z in the shell toggles zen; <leader>e opens the explorer")
    func leaderKeys() {
        var map = ShellKeymap()
        #expect(map.feed(.char("\\"), context: .reader, now: 0) == .pending)
        #expect(map.pendingDisplay == "\\")
        #expect(map.feed(.char("z"), context: .reader, now: 0.1) == .zen)
        #expect(map.feed(.char("\\"), context: .explorer, now: 1) == .pending)
        #expect(map.feed(.char("e"), context: .explorer, now: 1.1) == .explore)
    }

    @Test("a leader that is a shell key keeps its meaning")
    func leaderShellKey() {
        var map = ShellKeymap()
        map.leader = ","
        #expect(map.feed(.char(","), context: .explorer, now: 0) == .settings)
        map.leader = ";"
        #expect(map.feed(.char(";"), context: .reader, now: 0) == .pending)
        #expect(map.feed(.char("z"), context: .reader, now: 0.1) == .zen)
    }

    @Test(":zen is a host command and <leader>z a default map")
    func exAndMap() {
        #expect(VimState.defaultLeaderMaps.contains { $0.lhs == "z" && $0.rhs == ":zen<CR>" })
    }
}

@Suite("Keymap — Space ; is lumi's command line, : is vim only")
struct SpaceSemicolonTests {
    @Test func defaultMapsReachTheCommandLine() {
        #expect(VimState.defaultLeaderMaps.contains { $0.lhs == ";" && $0.leader && $0.rhs == ":lumi<CR>" })
        #expect(VimState.defaultLeaderMaps.contains { $0.lhs == "<Space>;" && !$0.leader && $0.rhs == ":lumi<CR>" })
    }

    @Test func spaceSemicolonInTheEditorEmitsLumi() {
        var st = VimState()
        st.addDefaultLeaderMaps()
        var b = TextBuffer(text: "abc", cursor: 0)
        var last: VimEffect?
        for k in VimInput.parse(notation: "<Space>;")! {
            let r = VimEngine.handle(k, state: st, buffer: b, at: 0)
            st = r.state; b = r.buffer
            if let e = r.effect { last = e }
        }
        #expect(last == .host("lumi"))
        #expect(b.cursor == 0)
        // `:lumi` and the leader chord reach it too.
        var st2 = VimState()
        st2.addDefaultLeaderMaps()
        var b2 = TextBuffer(text: "abc", cursor: 0)
        var last2: VimEffect?
        for k in VimInput.parse(notation: "\\;")! {
            let r = VimEngine.handle(k, state: st2, buffer: b2, at: 0)
            st2 = r.state; b2 = r.buffer
            if let e = r.effect { last2 = e }
        }
        #expect(last2 == .host("lumi"))
    }

    @Test func colonIsUnboundInTheShell() {
        var map = ShellKeymap()
        #expect(map.feed(.char(":"), context: .reader, now: 0) == nil)
        #expect(map.feed(.char(":"), context: .explorer, now: 1) == nil)
    }
}
