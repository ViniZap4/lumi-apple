import Foundation
import Observation

/// Reads and writes setting values for the screen. The app's implementation
/// routes writes through `PreferencesStore` (dual write) and refreshes the
/// live `LumiPreferences`.
@MainActor
public protocol SettingsAccess: AnyObject {
    func value(_ id: String) -> SettingValue
    /// `.null` only for a row in `resetRemoves`: it leaves the store.
    @discardableResult func set(_ id: String, _ value: SettingValue) -> Bool
    /// Whether the person changed the row.
    func isChanged(_ row: SettingRow) -> Bool
}

public extension SettingsAccess {
    func isChanged(_ row: SettingRow) -> Bool { value(row.id) != row.defaultValue }
}

/// One key of the `settings` keymap context (SPEC-KEYMAP §4.7).
public enum SettingsKey: Equatable, Sendable {
    case char(Character)
    case ctrl(Character)
    case down, up, left, right, enter, tab, shiftTab, escape
    /// `⌘` + a key (`⌘[`, `⌘]`).
    case command(Character)
}

/// What the view must do after a key.
public enum SettingsEffect: Equatable, Sendable {
    case none
    case close
    /// Focus the search field.
    case beginSearch
    /// `l` on a string row: the view edits it.
    case editString(String)
    /// `l` on an action row.
    case runAction(String)
    /// `l` on a list row (the view owns the editor).
    case openList(String)
    /// Enter on an extra row that is a panel: the view hands the keyboard to it.
    case openPanel(String)
    /// `Space Space`, `Space ;` and `?` (SPEC-KEYMAP §4.7).
    case palette
    case cmdline
    case help
    /// `Ctrl-o` / `Space [` / `⌘[` and the forward keys (SPEC-NAVEGACAO §1).
    case navBack
    case navForward
    /// `f` / `F`: hint mode (`split` = `F`).
    case hints(split: Bool)
}

/// The keymap command a key resolved to (the ids of `spec/vectors/keymap`).
public struct SettingsCommand: Equatable, Sendable {
    public var id: String?
    public var n: Int?
    public var pending: String?
    public static let unbound = SettingsCommand(id: nil)
    static func cmd(_ id: String, n: Int? = nil) -> SettingsCommand { SettingsCommand(id: id, n: n) }
}

/// A row of the screen that has no registry row (the AI panels,
/// the calendar feed): reachable by `j`/`k` like any other. `cycle` rows
/// change in place on `l`/Enter; the others are panels the view hands the
/// keyboard to.
public struct SettingsExtraRow: Sendable {
    public var id: String
    public var section: String
    public var cycle: (@MainActor @Sendable () -> Void)?
    public init(id: String, section: String, cycle: (@MainActor @Sendable () -> Void)? = nil) {
        self.id = id; self.section = section; self.cycle = cycle
    }
}

/// The settings screen state machine (SPEC-SETTINGS §7, SPEC-KEYMAP §4.7):
/// pure, no UI. The SwiftUI view renders it and feeds keys.
@MainActor
@Observable
public final class SettingsScreenModel {
    public struct Change: Equatable, Sendable { public var id: String; public var old: SettingValue; public var new: SettingValue }
    public typealias Unit = [Change]

    public enum Focus: Sendable { case sections, options }
    public enum ResetTarget: Equatable, Sendable { case row(String), section(String) }

    public let registry: SettingsRegistry
    public let platform: String
    @ObservationIgnored private let access: SettingsAccess
    @ObservationIgnored private let lang: () -> String
    @ObservationIgnored private let hidden: (SettingRow) -> Bool
    /// Rows whose editor is bespoke (vimrc, escape sequences, lists): the
    /// section reset leaves them alone.
    @ObservationIgnored public var keepOnReset: Set<String> = ["editor.vimrc"]

    /// Rows a reset takes out of the store, so that the person is someone
    /// who never chose (SPEC-THEMES §8.0). The others write the default.
    public static let resetRemoves: Set<String> = ["appearance.theme-dark", "appearance.theme-light"]
    private func resetValue(_ row: SettingRow) -> SettingValue { Self.resetRemoves.contains(row.id) ? .null : row.defaultValue }

    public private(set) var sectionIndex = 0
    public var focus: Focus = .sections
    public private(set) var optionIndex = 0
    public private(set) var query = ""
    public var searching = false
    public private(set) var stepperOpen = false
    public private(set) var pendingReset: ResetTarget?
    public private(set) var undoStack: [Unit] = []
    public private(set) var redoStack: [Unit] = []
    /// The row last changed (drives the flash) and a tick to retrigger it.
    public private(set) var flashID: String?
    public private(set) var flashTick = 0
    /// "unknown setting" after a link that matched nothing.
    public var notice: String?
    /// Bumps when values changed behind the screen's back (file watcher).
    public private(set) var revision = 0

    @ObservationIgnored private var count = ""
    @ObservationIgnored private var pendingG = false
    @ObservationIgnored private var pendingLeader = false
    @ObservationIgnored public var extraRows: [SettingsExtraRow] = []
    /// What the last key resolved to (the keymap vectors read it).
    public private(set) var lastCommand: SettingsCommand = .unbound
    @ObservationIgnored private var stepCoalesce: String?

    public init(registry: SettingsRegistry = .shared, platform: String = "apple", access: SettingsAccess,
                lang: @escaping () -> String, hidden: @escaping (SettingRow) -> Bool = { _ in false }) {
        self.registry = registry
        self.platform = platform
        self.access = access
        self.lang = lang
        self.hidden = hidden
    }

    // MARK: Derived

    public var language: String { lang() }

    func visible(_ row: SettingRow) -> Bool { SettingsUI.onPlatform(row, platform) && !hidden(row) }

    /// Sections that have at least one visible row, in taxonomy order.
    public var sections: [String] {
        registry.sections.filter { sec in
            registry.rows.contains { $0.section == sec && visible($0) } || extraRows.contains { $0.section == sec }
        }
    }

    public var currentSection: String? { sections.indices.contains(sectionIndex) ? sections[sectionIndex] : nil }

    public func rows(in section: String) -> [SettingRow] {
        registry.rows.filter { $0.section == section && visible($0) }
    }

    /// Ids shown on the right: the matches while a query is set (all
    /// sections), else the selected section's rows.
    public var optionIDs: [String] {
        if !query.isEmpty {
            let visibleIDs = Set(registry.rows.filter(visible).map(\.id))
            return SettingsUI.search(registry, query: query, lang: lang(), platform: platform).filter(visibleIDs.contains)
        }
        guard let s = currentSection else { return [] }
        return rows(in: s).map(\.id) + extraRows.filter { $0.section == s }.map(\.id)
    }

    public func isExtra(_ id: String) -> Bool { extraRows.contains { $0.id == id } }

    /// The focused id on the right, registry or extra.
    public var focusedID: String? {
        guard focus == .options, optionIDs.indices.contains(optionIndex) else { return nil }
        return optionIDs[optionIndex]
    }

    public var focusedRow: SettingRow? {
        guard focus == .options, optionIDs.indices.contains(optionIndex) else { return nil }
        return registry.byID[optionIDs[optionIndex]]
    }

    public func label(_ row: SettingRow) -> String { row.label[lang()] ?? row.label["en"] ?? row.id }
    public func help(_ row: SettingRow) -> String { row.help[lang()] ?? row.help["en"] ?? "" }
    public func sectionLabel(_ id: String) -> String { SettingsUI.sectionLabel(id, lang: lang()) }

    public func value(_ id: String) -> SettingValue { access.value(id) }

    public func isNonDefault(_ row: SettingRow) -> Bool {
        guard row.type != "action" else { return false }
        return access.isChanged(row)
    }

    /// Non-default count of a section ("Editor · 3").
    public func nonDefaultCount(_ section: String) -> Int {
        rows(in: section).filter(isNonDefault).count
    }

    /// Rows a reset can touch (not actions, not bespoke or list rows, only
    /// device-writable ones).
    func resettable(_ row: SettingRow) -> Bool {
        row.type != "action" && row.type != "list" && row.hasScope("device") && !keepOnReset.contains(row.id)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    // MARK: Navigation targets

    /// Opens on a deep link result.
    public func apply(link: SettingsUI.Link) {
        notice = link.notice == nil ? nil : "unknown-setting"
        switch link.target {
        case .root, .invalid:
            break
        case .section:
            if let s = link.section, let i = sections.firstIndex(of: s) { sectionIndex = i; focus = .sections; optionIndex = 0 }
        case .row:
            focusRow(link.id ?? "")
        }
    }

    /// Selects the section of `id` and focuses the row.
    public func focusRow(_ id: String) {
        guard let row = registry.byID[id], let i = sections.firstIndex(of: row.section) else { return }
        query = ""
        sectionIndex = i
        let ids = rows(in: row.section).map(\.id)
        if let j = ids.firstIndex(of: id) { optionIndex = j; focus = .options }
        flashID = id
        flashTick += 1
    }

    public func setQuery(_ q: String) {
        query = q
        optionIndex = 0
        if !q.isEmpty { focus = .options }
    }

    public func reload() { revision += 1 }

    /// A click on a section.
    public func selectSection(_ i: Int) {
        guard sections.indices.contains(i) else { return }
        query = ""
        sectionIndex = i
        optionIndex = 0
        focus = .sections
        pendingReset = nil
        closeStepper()
    }

    /// A click on a row of the list on the right.
    public func focusOption(_ i: Int) {
        guard optionIDs.indices.contains(i) else { return }
        focus = .options
        if optionIndex != i { closeStepper() }
        optionIndex = i
    }

    // MARK: Changes

    @discardableResult
    func write(_ units: [Change]) -> Bool {
        var done: Unit = []
        for c in units where access.value(c.id) != c.new {
            guard access.set(c.id, c.new) else { continue }
            done.append(c)
        }
        guard !done.isEmpty else { return false }
        undoStack.append(done)
        redoStack.removeAll()
        flashID = done.last?.id
        flashTick += 1
        return true
    }

    /// Sets one value as one undo unit (coalescing stepper presses).
    @discardableResult
    public func set(_ id: String, _ new: SettingValue, coalesce: Bool = false) -> Bool {
        let old = access.value(id)
        if coalesce, stepCoalesce == id, var top = undoStack.last, top.count == 1, top[0].id == id {
            guard access.set(id, new) else { return false }
            top[0].new = new
            undoStack[undoStack.count - 1] = top
            flashID = id; flashTick += 1
            return true
        }
        let ok = write([Change(id: id, old: old, new: new)])
        if ok { stepCoalesce = coalesce ? id : nil }
        return ok
    }

    public func undo() {
        guard var u = undoStack.popLast() else { return }
        stepCoalesce = nil
        u.reverse()
        for c in u { _ = access.set(c.id, c.old) }
        redoStack.append(u.reversed())
        flashID = u.first?.id; flashTick += 1
    }

    public func redo() {
        guard let u = redoStack.popLast() else { return }
        stepCoalesce = nil
        for c in u { _ = access.set(c.id, c.new) }
        undoStack.append(u)
        flashID = u.last?.id; flashTick += 1
    }

    /// Cycles an enum or toggles a bool; nil when the row is another type.
    func quickChange(_ row: SettingRow) -> Bool {
        let cur = access.value(row.id)
        switch row.type {
        case "bool":
            return set(row.id, .bool(!(cur.boolValue ?? false)))
        case "enum":
            let vals = row.values.listValue ?? []
            guard !vals.isEmpty else { return false }
            let i = vals.firstIndex(of: cur) ?? -1
            return set(row.id, vals[(i + 1) % vals.count])
        default:
            return false
        }
    }

    /// Step of a number row (`values.step`, else 1).
    func stepSize(_ row: SettingRow) -> Double { row.values.mapValue?["step"]?.doubleValue ?? 1 }

    public func step(_ n: Int, row: SettingRow) {
        guard row.type == "int" || row.type == "float" else { return }
        let cur = access.value(row.id).doubleValue ?? row.defaultValue.doubleValue ?? 0
        var next = cur + Double(n) * stepSize(row)
        // Float noise: keep the grid of the step.
        let s = stepSize(row)
        next = (next / s).rounded() * s
        if let mn = row.values.mapValue?["min"]?.doubleValue { next = max(next, mn) }
        if let mx = row.values.mapValue?["max"]?.doubleValue { next = min(next, mx) }
        set(row.id, .number(next), coalesce: true)
    }

    public func closeStepper() { stepperOpen = false; stepCoalesce = nil }

    /// The inline confirm names this target's count.
    public func confirmCount() -> Int {
        switch pendingReset {
        case .row: return 1
        case .section(let s): return rows(in: s).filter { resettable($0) && isNonDefault($0) }.count
        case nil: return 0
        }
    }

    public func confirmReset() {
        guard let t = pendingReset else { return }
        pendingReset = nil
        var changes: Unit = []
        switch t {
        case .row(let id):
            if let r = registry.byID[id] { changes = [Change(id: id, old: access.value(id), new: resetValue(r))] }
        case .section(let s):
            changes = rows(in: s).filter { resettable($0) && isNonDefault($0) }
                .map { Change(id: $0.id, old: access.value($0.id), new: resetValue($0)) }
        }
        write(changes)
    }

    public func cancelReset() { pendingReset = nil }

    private func requestReset() {
        stepperOpen = false
        switch focus {
        case .options:
            if let r = focusedRow, resettable(r), isNonDefault(r) { pendingReset = .row(r.id) }
        case .sections:
            if let s = currentSection, rows(in: s).contains(where: { resettable($0) && isNonDefault($0) }) { pendingReset = .section(s) }
        }
    }

    // MARK: Keys

    private func take() -> Int { let n = Int(count) ?? 1; count = ""; return max(n, 1) }

    private func move(_ delta: Int) {
        switch focus {
        case .sections:
            let n = sections.count
            guard n > 0 else { return }
            sectionIndex = min(max(sectionIndex + delta, 0), n - 1)
            optionIndex = 0
        case .options:
            let n = optionIDs.count
            guard n > 0 else { return }
            optionIndex = min(max(optionIndex + delta, 0), n - 1)
        }
    }

    private func jump(top: Bool) {
        switch focus {
        case .sections: sectionIndex = top ? 0 : max(sections.count - 1, 0); optionIndex = 0
        case .options: optionIndex = top ? 0 : max(optionIDs.count - 1, 0)
        }
    }

    /// Next/previous match in display order (matches are the list while a
    /// query is set).
    private func stepMatch(_ delta: Int) {
        guard !query.isEmpty else { return }
        let n = optionIDs.count
        guard n > 0 else { return }
        focus = .options
        optionIndex = ((optionIndex + delta) % n + n) % n
    }

    private func change() -> SettingsEffect {
        switch focus {
        case .sections:
            if !optionIDs.isEmpty { focus = .options; optionIndex = 0 }
            return .none
        case .options:
            if let id = focusedID, let extra = extraRows.first(where: { $0.id == id }) {
                if let cycle = extra.cycle { cycle(); flashID = id; flashTick += 1; return .none }
                return .openPanel(id)
            }
            guard let row = focusedRow else { return .none }
            switch row.type {
            case "bool", "enum":
                guard row.hasScope("device") else { return .none }
                _ = quickChange(row)
            case "int", "float":
                guard row.hasScope("device") else { return .none }
                stepperOpen = true
            case "string":
                guard row.hasScope("device") else { return .none }
                return .editString(row.id)
            case "list": return .openList(row.id)
            case "action": return .runAction(row.id)
            default: break
            }
            return .none
        }
    }

    /// Feeds one key. Never call it while a text field has focus. The
    /// command the key resolved to is left in `lastCommand`.
    @discardableResult
    public func press(_ key: SettingsKey) -> SettingsEffect {
        lastCommand = .unbound
        // The inline confirm swallows everything until answered.
        if pendingReset != nil {
            switch key {
            case .char("y"), .enter: confirmReset()
            default: cancelReset()
            }
            return .none
        }
        // The leader: `Space Space` opens the palette, `Space ;` the command line.
        if pendingLeader {
            pendingLeader = false
            switch key {
            case .char(" "): lastCommand = .cmd("palette.open"); return .palette
            case .char(";"): lastCommand = .cmd("cmdline.open"); return .cmdline
            case .char("["): lastCommand = .cmd("nav.back"); return .navBack
            case .char("]"): lastCommand = .cmd("nav.forward"); return .navForward
            default: return .none
            }
        }
        if case .char(" ") = key, !stepperOpen {
            pendingLeader = true
            count = ""; pendingG = false
            lastCommand = SettingsCommand(id: "pending", pending: "Space")
            return .none
        }
        if case .char(let c) = key, c.isNumber, !(c == "0" && count.isEmpty), !stepperOpen {
            count.append(c); pendingG = false
            lastCommand = SettingsCommand(id: "pending", pending: count)
            return .none
        }
        if case .char("g") = key, !stepperOpen {
            if pendingG { pendingG = false; count = ""; jump(top: true); lastCommand = .cmd("cursor.top"); return .none }
            pendingG = true
            lastCommand = SettingsCommand(id: "pending", pending: "g")
            return .none
        }
        pendingG = false
        if stepperOpen {
            func stepBy(_ n: Int) {
                lastCommand = .cmd("settings.step", n: n)
                if let r = focusedRow { step(n, row: r) }
            }
            switch key {
            case .char("h"), .left, .char("-"): stepBy(-1)
            case .char("l"), .right, .char("+"), .char("="): stepBy(1)
            case .char("H"): stepBy(-10)
            case .char("L"): stepBy(10)
            case .enter, .escape: lastCommand = key == .escape ? .cmd("settings.back") : .cmd("settings.change"); closeStepper()
            case .char("u"): lastCommand = .cmd("settings.undo"); closeStepper(); undo()
            case .ctrl("r"): lastCommand = .cmd("settings.redo"); closeStepper(); redo()
            default: break
            }
            return .none
        }
        switch key {
        case .char("j"), .down:
            let n = take(); lastCommand = .cmd("cursor.down", n: n); move(n)
        case .char("k"), .up:
            let n = take(); lastCommand = .cmd("cursor.up", n: n); move(-n)
        case .char("G"): count = ""; lastCommand = .cmd("cursor.bottom"); jump(top: false)
        case .ctrl("d"): let n = take(); lastCommand = .cmd("scroll.half", n: 1); move(8 * n)
        case .ctrl("u"): let n = take(); lastCommand = .cmd("scroll.half", n: -1); move(-8 * n)
        case .char("h"), .left:
            count = ""
            lastCommand = .cmd("settings.sections.focus")
            if focus == .options { focus = .sections }
        case .char("l"), .right, .enter:
            count = ""
            lastCommand = .cmd("settings.change")
            return change()
        case .char("/"): count = ""; searching = true; lastCommand = .cmd("explorer.filter"); return .beginSearch
        case .char("n"): lastCommand = .cmd("explorer.match.next"); stepMatch(take())
        case .char("N"): lastCommand = .cmd("explorer.match.prev"); stepMatch(-take())
        case .char("u"): count = ""; lastCommand = .cmd("settings.undo"); undo()
        case .ctrl("r"): count = ""; lastCommand = .cmd("settings.redo"); redo()
        case .char("R"): count = ""; lastCommand = .cmd("settings.reset"); requestReset()
        case .char("?"): count = ""; lastCommand = .cmd("help.open"); return .help
        case .ctrl("o"), .command("["): count = ""; lastCommand = .cmd("nav.back"); return .navBack
        case .ctrl("i"), .command("]"): count = ""; lastCommand = .cmd("nav.forward"); return .navForward
        case .char("f"): count = ""; lastCommand = .cmd("hints.start"); return .hints(split: false)
        case .char("F"): count = ""; lastCommand = .cmd("hints.start"); return .hints(split: true)
        case .tab, .shiftTab:
            // Scopes beyond the device arrive with S3/S4: nothing to cycle yet.
            count = ""
            lastCommand = .cmd("settings.scope", n: key == .tab ? 1 : -1)
        case .escape:
            count = ""
            lastCommand = .cmd("settings.back")
            if !query.isEmpty { setQuery(""); focus = .options; searching = false }
            else if focus == .options { focus = .sections }
            else { return .close }
        default: count = ""
        }
        return .none
    }

    /// The legend for the focused row, generated from the key table.
    public var legendKeys: [(key: String, action: String)] {
        var out: [(String, String)] = []
        if pendingReset != nil { return [("y", "confirm"), ("Esc", "cancel")] }
        if stepperOpen { return [("h l", "step"), ("H L", "big"), ("Enter", "ok")] }
        out.append(("l", "change"))
        if canUndo { out.append(("u", "undo")) }
        if canRedo { out.append(("^R", "redo")) }
        out.append(("R", "reset"))
        out.append(("/", "search"))
        return out
    }
}
