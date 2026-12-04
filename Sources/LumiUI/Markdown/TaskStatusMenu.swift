#if canImport(AppKit)
import AppKit
import LumiKit

/// The status picker as a context menu (right-click on a marker in the
/// reader, Live Preview, boards; SPEC-PROJECTS §2.3): the book's
/// statuses (icon, name, `[symbol]`) and the three modifiers.
@MainActor
public enum TaskStatusMenu {
    final class Item: NSMenuItem {
        var run: (() -> Void)?
        @objc func fire(_ sender: Any?) { run?() }
    }

    public static func make(symbol: String, modifier: String, set: StatusSet = OpsLive.activeStatuses,
                            pick: @escaping (TaskStatusChange) -> Void) -> NSMenu {
        let menu = NSMenu(title: L("tasks.menu.status"))
        func add(_ title: String, image: String?, on: Bool, _ change: TaskStatusChange) {
            let item = Item(title: title, action: #selector(Item.fire(_:)), keyEquivalent: "")
            item.target = item
            item.run = { pick(change) }
            item.state = on ? .on : .off
            if let image { item.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
            menu.addItem(item)
        }
        let header = NSMenuItem(title: L("tasks.menu.header"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let cur = set.of(GS(symbol)).symbol.str
        for st in set.list {
            add("\(st.name.str)  [\(st.symbol.str)]", image: TaskStatusLook.symbol(st.icon.str), on: st.symbol.str == cur,
                .set(symbol: st.symbol.str, modifier: nil))
        }
        menu.addItem(.separator())
        let modHeader = NSMenuItem(title: L("tasks.menu.modifier"), action: nil, keyEquivalent: "")
        modHeader.isEnabled = false
        menu.addItem(modHeader)
        for m in TaskModifier.all {
            add("\(m.name.str)  [\(cur == " " ? "␣" : cur)\(m.symbol.str)]", image: TaskStatusLook.modifierSymbol(m.symbol.str),
                on: modifier == m.symbol.str, .set(symbol: nil, modifier: m.symbol.str))
        }
        if !modifier.isEmpty { add(L("tasks.menu.no_modifier"), image: "minus.circle", on: false, .set(symbol: nil, modifier: "")) }
        return menu
    }
}
#endif
