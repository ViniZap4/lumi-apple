#if canImport(AppKit)
import AppKit

/// Modo zen's window surface: no strip at the top. The note runs up
/// under the transparent title bar, and nothing there clips it: no
/// separator line, and no scroll edge effect. macOS 26 gives every
/// scroll view that reaches under the title bar a "pocket" (a blur or an
/// opaque band over the strip), which cut the first line off in zen
/// (owner report, 2026-12-01). There is no public switch for it on an
/// NSScrollView; `allowedPocketEdges` (AppKit, macOS 26) is set only when
/// the scroll view answers it, and restored when zen ends.
@MainActor
public enum ZenWindowSurface {
    private static let key = "allowedPocketEdges"
    /// Scroll views zen changed, with their original value.
    private static let saved = NSMapTable<NSScrollView, NSNumber>.weakToStrongObjects()

    /// Apply (or undo) the zen surface on `window`'s content. Idempotent:
    /// call it again when the content changes (another note, a split).
    public static func apply(_ on: Bool, to window: NSWindow?) {
        guard let window else { return }
        window.titlebarSeparatorStyle = on ? .none : .automatic
        guard let root = window.contentView else { return }
        if on {
            forEachScrollView(in: root) { s in
                guard s.responds(to: NSSelectorFromString("setAllowedPocketEdges:")) else { return }
                if saved.object(forKey: s) == nil, let v = s.value(forKey: key) as? NSNumber {
                    saved.setObject(v, forKey: s)
                }
                if (s.value(forKey: key) as? NSNumber)?.intValue != 0 { s.setValue(0, forKey: key) }
            }
        } else {
            for s in (saved.keyEnumerator().allObjects as? [NSScrollView]) ?? [] {
                if let v = saved.object(forKey: s), s.responds(to: NSSelectorFromString("setAllowedPocketEdges:")) {
                    s.setValue(v, forKey: key)
                }
            }
            saved.removeAllObjects()
        }
    }

    /// Scroll views in `root` that draw a pocket (tests, diagnostics).
    public static func pocketCount(in root: NSView) -> Int {
        var n = 0
        func walk(_ v: NSView) {
            if String(describing: type(of: v)).contains("ScrollPocket") { n += 1 }
            v.subviews.forEach(walk)
        }
        walk(root)
        return n
    }

    private static func forEachScrollView(in v: NSView, _ body: (NSScrollView) -> Void) {
        if let s = v as? NSScrollView { body(s) }
        for sub in v.subviews { forEachScrollView(in: sub, body) }
    }
}
#endif
