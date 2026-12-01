#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Reading ⇄ Edit on a canvas / board swaps the pane's structured view
/// (`.id(path#mode)` under an animated route change, as the App's note
/// pane does). The new view appears before the old one disappears, so a
/// per-pane slot the old view clears on its way out must not clear what
/// the new view registered (keys, retained live session).
@Suite("Structured view swap (offscreen)", .serialized)
@MainActor
struct StructuredHostSwapTests {
    @MainActor
    final class Pane: ObservableObject {
        @Published var mode = "reading"
        /// The pane's key slot, as the App keeps it per leaf.
        var keys = OwnedSlots<Int, (StructuredKey) -> Bool>()
        var log: [String] = []
    }

    /// One structured host per mode, with its own owner token (the App's
    /// `StructuredPane`).
    struct Host: View {
        let mode: String
        let pane: Pane
        @State private var token = UUID().uuidString

        var body: some View {
            StructuredNoteView(
                kind: .canvas, body: FileOperations.emptyCanvas, source: .local(MemoryLiveText(FileOperations.emptyCanvas)),
                motion: false, embedded: true,
                keySink: { [pane, mode, token] h in
                    pane.log.append((h == nil ? "clear " : "set ") + mode)
                    pane.keys.set(h, for: 1, owner: token)
                },
                readOnly: mode == "reading"
            )
        }
    }

    struct Root: View {
        @ObservedObject var pane: Pane
        var body: some View {
            Host(mode: pane.mode, pane: pane)
                .id("maps/plan.canvas#" + pane.mode)
                .animation(.easeOut(duration: 0.2), value: pane.mode)
                .frame(width: 400, height: 300)
        }
    }

    private func pump(_ host: NSView, _ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test("Reading → Edit keeps the new view's key handler (the old one leaves after)")
    func swapKeepsKeys() {
        _ = NSApplication.shared
        let pane = Pane()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Root(pane: pane))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = host
        pump(host, 0.1)
        #expect(pane.keys[1] != nil)

        pane.mode = "canvas"
        pump(host, 0.6)
        // The swap really is new-in-before-old-out.
        #expect(pane.log == ["set reading", "set canvas", "clear reading"])
        // …and the Edit view still owns the pane's keys.
        #expect(pane.keys[1] != nil)
        #expect(pane.keys[1]?(StructuredKey("a")) == true)
        window.contentView = nil
        window.close()
    }

    @Test("owned slots: only the owner clears its value")
    func ownedSlots() {
        var s = OwnedSlots<Int, String>()
        s.set("old", for: 1, owner: "a")
        s.set("new", for: 1, owner: "b")
        s.set(nil, for: 1, owner: "a")
        #expect(s[1] == "new")
        s.set(nil, for: 1, owner: "b")
        #expect(s[1] == nil)
        #expect(s.owner(of: 1) == nil)
    }
}
#endif
