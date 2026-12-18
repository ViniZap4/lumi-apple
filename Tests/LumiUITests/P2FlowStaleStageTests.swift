#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import LumiKit
@testable import LumiUI

/// Crash 2026-12-18 (EXC_BREAKPOINT in `P2FlowBoard.step`, inside
/// `ForEachChild.updateValue` during `NSHostingView.layout`): a stacked
/// step's ForEach child re-ran its body with the stage index it was built
/// from and read `model.columns[ci]` live after the columns shrank. The
/// board stays mounted here while the model changes between layout passes.
@Suite("Quadro vivo: the board survives model changes between layouts", .serialized)
@MainActor
struct P2FlowStaleStageTests {
    final class Box { var config: P2Config; init(_ c: P2Config) { config = c } }

    /// The flow registry without the stacked Reprovado stage.
    static var narrowYAML: String {
        P2FlowRenderTests.yaml.replacingOccurrences(of: """
              - id: rejected
                name: Reprovado
                category: active
                step: 3
                to: [doing]
                icon: cross
                tone: danger

            """, with: "")
            .replacingOccurrences(of: "to: [done, rejected]", with: "to: [done]")
    }

    static func model(_ box: Box) async -> P2ViewModel {
        let mem = MemoryProjectBackend(texts: P2FlowRenderTests.texts, today: "2026-12-08")
        mem.p2 = box.config
        let vm = P2ViewModel(backend: mem, scope: "Projetos/lumi-mac.md") { [weak mem, box] in
            guard let mem else { throw ProjectError("closed") }
            return P2Book(notes: P2Local.notes(mem.texts, today: mem.today), paths: Array(mem.texts.keys),
                          config: box.config, today: mem.today, me: "vinizap")
        }
        await vm.reload()
        vm.setView(.board)
        return vm
    }

    static func host(_ vm: P2ViewModel) -> NSHostingView<some View> {
        let size = NSSize(width: 1280, height: 760)
        let root = P2FlowBoard(model: vm)
            .environment(\.theme, LumiTheme.tokyoNight.tokens)
            .environment(\.lumiMotionPolicy, .reduced)
            .frame(width: size.width, height: size.height)
        let h = NSHostingView(rootView: root)
        h.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = h
        P2FlowRenderTests.windows.append(win)
        return h
    }

    @Test("the stacked step loses a stage, the view switches and comes back: the mounted board never traps")
    func modelChangesBetweenLayouts() async throws {
        let box = Box(P2Config.parseYAML(P2FlowRenderTests.yaml))
        let vm = await Self.model(box)
        #expect(vm.steps.contains { $0.stages.count == 2 })
        let h = Self.host(vm)
        P2ProjectRenderTests.settle(h)

        // a refresh drops the stacked Reprovado stage (the registry changed)
        box.config = P2Config.parseYAML(Self.narrowYAML)
        await vm.reload()
        #expect(!vm.steps.contains { $0.stages.count == 2 })
        P2ProjectRenderTests.settle(h)

        // and back, then view switches that rebuild or empty the columns
        box.config = P2Config.parseYAML(P2FlowRenderTests.yaml)
        await vm.reload()
        P2ProjectRenderTests.settle(h)
        for v in [P2ViewID.cycle, .board, .list, .board, .reports, .board, .roadmap, .board] {
            vm.setView(v)
            h.layoutSubtreeIfNeeded()
            P2ProjectRenderTests.settle(h)
        }
        #expect(vm.steps.contains { $0.stages.count == 2 })
    }
}
#endif
