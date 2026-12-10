#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// LUMI-242 / LUMI-271: the panel is its own hint layer while it has the
/// focus (its task rows, chips, flow targets and comment buttons).
@Suite("Issue panel hints", .serialized)
@MainActor
struct P2PanelHintsTests {
    @Test("panel layer keeps only the panel's ids; the window layer keeps all")
    func layerSelection() {
        let ids = ["p2.1.card.a", "p2panel.9.field.0", "p2panel.9.close", "p2panel.9.body.0", "p2panel.77.field.0", "chip"]
        let panel = P2PanelHints.select(ids, id: { $0 }, layer: .panel, panelPrefix: "p2panel.9")
        #expect(panel == ["p2panel.9.field.0", "p2panel.9.close", "p2panel.9.body.0"])
        #expect(P2PanelHints.select(ids, id: { $0 }, layer: .window, panelPrefix: "p2panel.9") == ids)
    }
}
#endif
