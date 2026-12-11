import SwiftUI
import LumiKit

/// A board column's body (SPEC-QUADRO-VIVO §11, LUMI-290): as tall as its
/// content up to `maxHeight`, then it scrolls inside itself. The focused
/// item (`focus`, a rect in `space`, the content's own coordinate space)
/// is kept in view with a minimal scroll (`nearest`). Nothing runs at rest.
struct ColumnFitScroll<Content: View>: View {
    /// The tallest the column may be (∞: as tall as its content).
    var maxHeight: CGFloat
    /// The content's named coordinate space (items measure in it).
    var space: String
    /// The focused item's rect in `space` (nil: nothing to reveal).
    var focus: CGRect?
    var animation: Animation?
    @ViewBuilder var content: () -> Content

    @State private var contentH: CGFloat = 0
    @State private var position = ScrollPosition()
    @State private var offset: CGFloat = 0

    static var margin: CGFloat { 12 }

    private var height: CGFloat {
        maxHeight.isFinite ? min(contentH, max(0, maxHeight)) : contentH
    }

    private var fits: Bool { contentH <= height + 0.5 }

    var body: some View {
        ScrollView(.vertical) {
            content()
                .coordinateSpace(.named(space))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentH = $0 }
        }
        .scrollIndicators(fits ? .never : .automatic)
        .scrollDisabled(fits)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in offset = y }
        .frame(height: max(1, height))
        .onChange(of: focus) { _, _ in reveal() }
        .onChange(of: maxHeight) { _, _ in reveal(animated: false) }
        .onChange(of: contentH) { _, _ in reveal(animated: false) }
    }

    private func reveal(animated: Bool = true) {
        let vh = height
        guard let f = focus, vh > 0, !fits else { return }
        let m = Self.margin
        var y = offset
        if f.maxY + m > y + vh { y = f.maxY + m - vh }
        if f.minY - m < y { y = f.minY - m }
        y = max(0, min(y, contentH - vh))
        guard abs(y - offset) > 0.5 else { return }
        offset = y
        if animated, let animation {
            withAnimation(animation) { position.scrollTo(y: y) }
        } else {
            position.scrollTo(y: y)
        }
    }
}
