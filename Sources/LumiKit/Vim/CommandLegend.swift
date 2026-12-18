import Foundation

/// Where the keyboard is: decides which keys the command legend shows.
public enum LegendContext: String, Sendable, Hashable, CaseIterable {
    case explorer, reader
    /// The split preview, focused for keyboard reading.
    case preview
    /// The books sidebar, focused.
    case sidebar
    case normal, insert, replace
    case visual, visualLine, visualBlock
    case operatorPending
    case commandLine, search
    case substituteConfirm
    case palette, prompt, confirm, filter, books, help
    /// The book's empty home (no note open).
    case home
    /// A hover card opened with `K`.
    case hover
}

/// What a click on a legend item does — the same as typing its keys.
public enum LegendAction: Sendable, Hashable {
    /// Shell keys, fed to the shell key handler (`j`, `gg`, `⌃w v` is
    /// better as `.app`).
    case keys(String)
    /// Vim key notation sent to the focused editor (`i`, `<Esc>`, `za`).
    case vim(String)
    /// An app action (`vsplit`, `zoom`, `explorer`, `hints`, …).
    case app(String)
    /// An ex command the app runs (`preview split`, `only`).
    case ex(String)
}

public struct LegendItem: Sendable, Hashable {
    public var keys: String
    public var label: String
    /// Clicking the item runs this (nil: display only).
    public var action: LegendAction?
    /// Longer tooltip.
    public var tip: String?

    public init(_ keys: String, _ label: String, _ action: LegendAction? = nil, tip: String? = nil) {
        self.keys = keys
        self.label = label
        self.action = action
        self.tip = tip
    }
}

/// Command legend (which-key style): the handful of keys that matter in
/// the current context, and the completions while a key sequence is
/// pending (`g…`, `z…`, `"…`, a count, an operator, the leader). Pure —
/// the views resolve the context, this decides what to show. Mirrors the
/// web client's `legend.ts`; one compact line, `?` has the full keymap.
public enum CommandLegend {
    public struct Extras: Sendable, Hashable {
        /// Vim leader as key notation (`\`, `,`, `<Space>`).
        public var leader: String
        /// Leader mappings: keys AFTER the leader → their right-hand side.
        public var leaderMaps: [LegendItem]
        /// Insert-mode escape sequences (`jj`).
        public var escapeSequences: [String]
        /// Recording a macro into this register.
        public var recording: Character?
        /// Source mode (the split preview keys apply).
        public var source: Bool
        /// The split preview shows.
        public var split: Bool
        /// The pane hint (`⌃h ⌃l panes`) when several panes show.
        public var pane: LegendItem?

        public init(leader: String = "\\", leaderMaps: [LegendItem] = [], escapeSequences: [String] = [], recording: Character? = nil,
                    source: Bool = false, split: Bool = false, pane: LegendItem? = nil) {
            self.leader = leader
            self.leaderMaps = leaderMaps
            self.escapeSequences = escapeSequences
            self.recording = recording
            self.source = source
            self.split = split
            self.pane = pane
        }
    }

    // MARK: Shell (explorer / reader) — web `legend.ts` parity, priority order

    static var shellG: [LegendItem] { [
        .init("gg", L("keys.top"), .keys("gg")), .init("ge", L("keys.bottom"), .keys("ge")), .init("gf", L("keys.follow_link"), .keys("gf")),
        .init("gb", L("keys.books"), .app("books")), .init("gh", L("keys.book_root"), .keys("gh")), .init("g1–9", L("keys.book_n")),
    ] }
    static var shellZ: [LegendItem] { [.init("zp", L("keys.preview"), .keys("zp")), .init("zh", L("keys.book_root"), .keys("zh"))] }

    /// After `⌃w` (shell or editor) — web `PANE_W` plus zoom.
    public static var windowCommands: [LegendItem] { [
        .init("v", L("keys.split_right"), .app("vsplit")), .init("s", L("keys.split_below"), .app("hsplit")),
        .init("h j k l", L("keys.move_to_pane")), .init("z", L("keys.zoom"), .app("zoom"), tip: L("keys.tip.zoom")),
        .init("q", L("keys.close_pane"), .app("closePane")), .init("o", L("keys.only_this"), .app("onlyPane")),
        .init("=", L("keys.equalize"), .app("equalPanes")), .init("f ⏎", L("keys.link_split")), .init("F", L("keys.link_below")),
        .init("w", L("keys.next_pane"), .app("panes")), .init("p", L("keys.previous_pane")), .init("< > + -", L("keys.resize")),
        .init("Esc", L("keys.cancel")),
    ] }

    /// The floating explorer, files level (web `FLOAT_ITEMS`).
    public static var floatItems: [LegendItem] { [
        .init("j k", L("keys.move"), .keys("j")), .init("h l", L("keys.folders"), .keys("l"), tip: L("keys.tip.h_root")),
        .init("⏎", L("keys.open_here"), .keys("⏎")), .init("⌃v", L("keys.split_right"), .keys("⌃v")), .init("⌃s", L("keys.split_below"), .keys("⌃s")),
        .init("/", L("keys.filter"), .keys("/")), .init("a r d", L("keys.new_rename_delete"), .keys("a")), .init("y p", L("keys.copy"), .keys("y")),
        .init("Esc q", L("keys.close"), .keys("Esc")), .init("f", L("keys.hints"), .keys("f")), .init("gb", L("keys.books"), .keys("gb")),
        .init("e", L("keys.edit"), .keys("e")), .init("⇧F10", L("keys.menu")), .init("gg G", L("keys.top_end"), .keys("gg")),
        .init("H L", L("keys.history"), .keys("H")), .init(".", L("keys.hidden"), .keys(".")), .init("zp", L("keys.preview"), .keys("zp")),
        .init("?", L("keys.keys"), .keys("?")),
    ] }

    /// The book switcher under the chip (web `BOOKS_ITEMS`).
    public static var booksItems: [LegendItem] { [
        .init("j k", L("keys.move"), .keys("j")), .init("⏎ l", L("keys.open_book"), .keys("⏎")), .init("o", L("keys.beside"), .keys("o")),
        .init("/", L("keys.filter"), .keys("/")), .init("Tab", L("keys.list")), .init("Esc q", L("keys.close"), .keys("Esc")), .init("a", L("keys.new_book")),
        .init("g1–9", L("keys.book")), .init("[ ]", L("keys.prev_next_book"), .keys("]")), .init("n N", L("keys.results"), .keys("n")),
        .init("f", L("keys.hints")),
    ] }

    /// A keyboard hover card (web `HOVER_ITEMS`).
    public static var hoverItems: [LegendItem] { [
        .init("j k", L("keys.scroll"), .keys("j")), .init("d u", L("keys.half_page"), .keys("d")), .init("⏎", L("keys.open"), .keys("⏎")),
        .init("⌃w f", L("keys.open_in_split"), .keys("v")), .init("⌃w F", L("keys.split_below"), .keys("s")), .init("Esc q", L("keys.close"), .keys("Esc")),
    ] }

    /// The book's empty home (web `home`).
    /// The empty book (HOME2, owner 2026-12-03): a quiet backdrop behind
    /// the explorer; Esc goes back to Início. pt-BR, web order.
    public static var homeItems: [LegendItem] { [
        .init("-", L("keys.explorer"), .app("explorer"), tip: L("keys.tip.home_explorer")),
        .init("Esc", L("keys.home"), .keys("Esc"), tip: L("keys.tip.home_back")),
        .init("a", L("keys.new_note"), .keys("a")),
        .init("gb", L("keys.books"), .app("books"), tip: L("keys.tip.home_books")),
        .init("[ ]", L("keys.previous_next_book_long"), .keys("]")), .init("space", L("keys.commands"), .keys(" ")), .init("?", L("keys.keys"), .keys("?")),
        .init("F", L("keys.hints"), .app("hints"), tip: L("keys.tip.home_hints")),
        .init("H L", L("keys.history"), .keys("H")), .init("space ;", L("keys.command_line"), .keys(";")), .init("R", L("keys.refresh"), .keys("R")),
        .init("⌘,", L("keys.settings"), .app("settings")),
    ] }

    static var readerItems: [LegendItem] { [
        .init("j k", L("keys.scroll"), .keys("j")), .init("d u", L("keys.half_page"), .keys("d")),
        .init("-", L("keys.explorer"), .keys("-"), tip: L("keys.tip.reader_explorer")),
        .init("e i", L("keys.edit"), .keys("e")), .init("gg G", L("keys.top_end"), .keys("gg")),
        .init("q", L("keys.close"), .keys("q"), tip: L("keys.tip.reader_close")),
        .init("⌃w v", L("keys.split"), .app("vsplit"), tip: L("keys.tip.reader_split")),
        .init("K", L("keys.preview_link"), .keys("K"), tip: L("keys.tip.reader_preview")),
        .init("gf", L("keys.follow_link"), .keys("gf"), tip: L("keys.tip.reader_follow")),
        .init("H L", L("keys.back_forward"), .keys("H"), tip: L("keys.tip.reader_history")),
        .init("y", L("keys.copy"), .keys("y")), .init("F", L("keys.hints"), .app("hints"), tip: L("keys.tip.reader_hints")),
        // (pane item lands here)
        .init("space", L("keys.commands"), .keys(" ")), .init("?", L("keys.keys"), .keys("?")),
        .init("/ n", L("keys.find"), .keys("/")), .init("{ }", L("keys.heading"), .keys("}")), .init("gb", L("keys.books"), .app("books")),
        .init("⌘E", L("keys.edit"), .keys("e")), .init("space ;", L("keys.command"), .keys(";")), .init("[ ]", L("keys.prev_next_book"), .keys("]")),
        .init("⌘,", L("keys.settings"), .app("settings")),
    ] }

    static var previewItems: [LegendItem] { [
        .init("j k", L("keys.scroll"), .keys("j")), .init("d u", L("keys.half_page"), .keys("d")),
        .init("{ }", L("keys.heading"), .keys("}"), tip: L("keys.tip.preview_heading")),
        .init("/", L("keys.find"), .keys("/"), tip: L("keys.tip.preview_find")),
        .init("f", L("keys.hints"), .keys("f"), tip: L("keys.tip.preview_hints")),
        .init("q ⌃h", L("keys.editor"), .keys("q"), tip: L("keys.tip.preview_back")),
        .init("y", L("keys.copy"), .keys("y")), .init("gg G", L("keys.top_end"), .keys("gg")), .init("n N", L("keys.next_match"), .keys("n")),
        .init("⏎ gf", L("keys.open_link")), .init("K", L("keys.preview_link"), .keys("K")), .init("-", L("keys.explorer"), .keys("-")),
        .init("space", L("keys.page"), .keys(" ")), .init("⌃w w", L("keys.next_pane"), .app("panes")), .init("?", L("keys.keys"), .keys("?")),
    ] }

    static var headingChord: [LegendItem] { [.init("[[", L("keys.prev_heading"), .keys("[[")), .init("]]", L("keys.next_heading"), .keys("]]"))] }

    /// Explorer / reader / preview / sidebar / home / hover legend;
    /// `pending` is the shell keymap's pending keys (`g`, `z`, `^W`, a
    /// count). `pane` is the pane hint the host adds when it applies.
    public static func shellItems(_ ctx: LegendContext, pending: String = "", pane: LegendItem? = nil) -> [LegendItem] {
        let digits = pending.prefix(while: { $0.isASCII && $0.isNumber })
        let chord = pending.dropFirst(digits.count)
        if ctx == .hover { return hoverItems }
        if ctx == .books { return booksItems }
        if chord == "^W" { return windowCommands }
        if chord == "g" { return ctx == .preview ? [.init("gg", L("keys.top"), .keys("gg"))] : shellG }
        if chord == "z" { return shellZ }
        if chord == "[" || chord == "]" { return headingChord }
        if !digits.isEmpty {
            switch ctx {
            case .explorer, .home:
                return [.init("\(digits)j", L("keys.count.down", String(digits))), .init("\(digits)k", L("keys.count.up", String(digits))), .init("Esc", L("keys.cancel"))]
            case .preview:
                return [.init("\(digits)j", L("keys.count.scroll", String(digits))), .init("\(digits)}", L("keys.count.headings", Int(digits) ?? 0)), .init("Esc", L("keys.cancel"))]
            default:
                return [.init("\(digits)j", L("keys.count.scroll", String(digits))), .init("\(digits)k", L("keys.count.scroll_up", String(digits)))]
            }
        }
        var out: [LegendItem]
        switch ctx {
        case .explorer: return floatItems
        case .home: out = homeItems
        case .preview: out = previewItems
        case .sidebar:
            return [
                .init("j k", L("keys.move")), .init("⏎ l", L("keys.open_book")), .init("gg G", L("keys.top_end")), .init("g1–9", L("keys.book_n")),
                .init("Esc ⌃l", L("keys.back")), .init("?", L("keys.keys")),
            ]
        default: out = readerItems
        }
        if let pane, ctx == .reader || ctx == .preview {
            // After `F` hints (web order), before `space`.
            let at = out.firstIndex { $0.keys == "space" } ?? out.count
            out.insert(pane, at: at)
        }
        return out
    }

    /// Which items fit on one line (web `fitLegend`). `widths[i]` is item
    /// i's measured width in priority order, `gap` the space between
    /// items, `available` the room. Greedy in priority order: an item
    /// that does not fit is skipped and smaller, lower-priority ones may
    /// still take the remaining room; the result keeps priority order.
    /// When something is left out, `reserve` (the "⋯" marker) stays free.
    public static func fit(widths: [Double], available: Double, gap: Double, reserve: Double = 0) -> (shown: [Int], overflow: Bool) {
        let total = widths.reduce(0, +) + gap * Double(max(0, widths.count - 1))
        if total <= available { return (Array(widths.indices), false) }
        let room = available - reserve - gap
        var shown: [Int] = []
        var used = 0.0
        for (i, w) in widths.enumerated() {
            let need = w + (shown.isEmpty ? 0 : gap)
            if used + need <= room {
                shown.append(i)
                used += need
            }
        }
        return (shown, shown.count < widths.count)
    }

    // MARK: Editor (vim)

    static var vimG: [LegendItem] { [
        .init("gg", L("keys.top")), .init("gj gk", L("keys.display_line")), .init("ge", L("keys.word_end_back")), .init("g_", L("keys.last_char")),
        .init("gu gU g~", L("keys.case")), .init("gv", L("keys.reselect")), .init("gJ", L("keys.join")), .init("gp gP", L("keys.put_after")),
        .init("gi", L("keys.insert_again")), .init("g* g#", L("keys.search_part")), .init("g&", L("keys.s_all_lines")), .init("gf", L("keys.follow_link")),
    ] }
    static var vimZ: [LegendItem] { [
        .init("zz", L("keys.center")), .init("zt", L("keys.to_top")), .init("zb", L("keys.to_bottom")), .init("z. z⏎ z-", L("keys.plus_first_char")),
    ] }
    static var vimBigZ: [LegendItem] { [.init("ZZ", L("keys.save_close")), .init("ZQ", L("keys.close_discard"))] }
    static var registers: [LegendItem] { [
        .init("a–z", L("keys.named")), .init("A–Z", L("keys.append")), .init("0", L("keys.last_yank")), .init("1–9", L("keys.deletes")),
        .init("+ *", L("keys.clipboard")), .init("_", L("keys.black_hole")), .init(". : / %", L("keys.read_only")),
    ] }
    static var textObjects: [LegendItem] { [
        .init("w W", L("keys.word")), .init("s", L("keys.sentence")), .init("p", L("keys.paragraph")), .init("\" ' `", L("keys.quotes")),
        .init("( [ { <", L("keys.brackets")), .init("b B", L("keys.parens_braces")), .init("t", L("keys.tag")),
    ] }
    static var operatorMotions: [LegendItem] { [
        .init("w e b", L("keys.word")), .init("iw aw", L("keys.inner_a_word")), .init("ip ap", L("keys.paragraph")),
        .init("i\" i( i[", L("keys.inside")), .init("$ 0 ^", L("keys.to_end_start")), .init("j k", L("keys.lines")),
        .init("f t", L("keys.to_char")), .init("/ n", L("keys.to_match")), .init("gg G", L("keys.to_top_end")),
    ] }

    /// Legend for the editor (and the generic overlays: palette, prompt …).
    public static func items(_ ctx: LegendContext, pending: VimPendingInfo = VimPendingInfo(), extras: Extras = Extras()) -> [LegendItem] {
        switch ctx {
        case .explorer, .reader, .preview, .sidebar, .home, .hover, .books:
            return shellItems(ctx, pending: pending.display)
        default:
            break
        }

        if [.normal, .visual, .visualLine, .visualBlock, .operatorPending].contains(ctx), !pending.isEmpty {
            if let c = pendingItems(pending, extras: extras) { return c }
        }

        switch ctx {
        case .normal:
            let leader = displayLeader(extras.leader)
            var out: [LegendItem] = [
                .init("i a o", L("keys.insert"), .vim("i")), .init("v V", L("keys.visual"), .vim("v")), .init("dd yy p", L("keys.cut_copy_paste")),
                .init("u ⌃r", L("keys.undo_redo"), .vim("u"), tip: L("keys.tip.undo")), .init("/ n", L("keys.search"), .vim("/")),
                .init("-", L("keys.explorer"), .ex("explore"), tip: L("keys.tip.normal_explorer")),
            ]
            if extras.source {
                out.append(.init("\(leader)p", extras.split ? L("keys.hide_preview") : L("keys.preview"), .ex("preview split"),
                                 tip: L("keys.tip.normal_preview")))
            }
            if extras.split, extras.pane != nil {
                out.append(.init("⌃l", L("keys.read_preview"), .app("readPreview"), tip: L("keys.tip.normal_read_preview")))
            } else if let pane = extras.pane {
                out.append(pane)
            }
            out += [
                .init(":q", L("keys.close"), .ex("q")),
                .init("gf K", L("keys.follow_preview_link"), .ex("hover"), tip: L("keys.tip.normal_follow")),
                .init("⌃w v", L("keys.split"), .ex("vsplit"), tip: L("keys.tip.normal_split")),
                .init("⌘E", L("keys.reading"), .app("reading")), .init("ciw", L("keys.change_word"), .vim("ciw")), .init(".", L("keys.repeat"), .vim(".")),
                .init(">> <<", L("keys.indent"), .vim(">>")), .init("* #", L("keys.word_search"), .vim("*")), .init("gg G", L("keys.top_end"), .vim("gg")),
                .init("ma 'a", L("keys.marks"), tip: L("keys.tip.marks")),
                .init("\"a", L("keys.registers"), tip: L("keys.tip.registers")), .init("zz", L("keys.center"), .vim("zz")),
                .init("⌥⌘L ⌥⌘S", extras.source ? L("keys.live_preview") : L("keys.source"), .app("toggleMode")), .init(":", L("keys.ex"), .vim(":")),
            ]
            if extras.split { out.append(.init("⌥⌘P", L("keys.split"), .ex("preview split"))) }
            if let r = extras.recording { out.insert(.init("q", L("keys.stop_recording", String(r)), .vim("q")), at: 0) }
            if !extras.leaderMaps.isEmpty { out.insert(.init(leader, L("keys.leader")), at: min(6, out.count)) }
            return out
        case .insert:
            let esc = extras.escapeSequences.isEmpty ? "Esc" : "Esc " + extras.escapeSequences.joined(separator: " ")
            return [
                .init(esc, "normal", .vim("<Esc>")), .init("[[", L("keys.link_a_note")), .init("⌃w", L("keys.delete_word")),
                .init("⌃u", L("keys.delete_line_start")), .init("⌃o", L("keys.one_normal_cmd")), .init("⌘E", L("keys.reading"), .app("reading")),
                .init("⌃r{r}", L("keys.paste_register")), .init("⌃t ⌃d", L("keys.indent")),
            ]
        case .replace:
            return [.init("Esc", L("keys.normal")), .init("⌫", L("keys.restore")), .init("^R{r}", L("keys.paste_register"))]
        case .visual, .visualLine:
            var out: [LegendItem] = [
                .init("y d c", L("keys.copy_cut_change"), .vim("y")), .init("> <", L("keys.indent"), .vim(">")), .init("~ u U", L("keys.case"), .vim("~")),
                .init("Esc", L("keys.normal"), .vim("<Esc>")), .init("o", L("keys.other_end"), .vim("o")), .init("iw ip", L("keys.select_word_para")),
                .init("J", L("keys.join"), .vim("J")), .init(":", L("keys.ex_on_range"), .vim(":")),
            ]
            if ctx == .visualLine { out.removeAll { $0.keys == "iw ip" } }
            return out
        case .visualBlock:
            return [
                .init("I A", L("keys.insert_on_lines")), .init("c", L("keys.change")), .init("d y", L("keys.cut_copy")),
                .init("$", L("keys.to_line_end")), .init("o O", L("keys.corners")), .init("r", L("keys.replace")), .init("Esc", L("keys.normal")),
            ]
        case .operatorPending:
            return operatorMotions
        case .commandLine:
            return [
                .init("⏎", L("keys.run")), .init("Esc", L("keys.cancel")), .init("↑ ↓", L("keys.history")), .init("^R{r}", L("keys.register")),
                .init(":s/a/b/g", L("keys.replace")), .init(":g/x/d", L("keys.global")), .init(":norm", L("keys.keys_on_lines")),
            ]
        case .search:
            return [
                .init("⏎", L("keys.search")), .init("Esc", L("keys.cancel")), .init("↑ ↓", L("keys.history")), .init("^R{r}", L("keys.register")),
                .init("\\c \\C", L("keys.case")), .init("\\< \\>", L("keys.word")),
            ]
        case .substituteConfirm:
            return [
                .init("y", L("keys.replace")), .init("n", L("keys.skip")), .init("a", L("keys.all")), .init("l", L("keys.this_stop")), .init("q Esc", L("keys.stop")),
            ]
        case .palette:
            return [.init("↑ ↓ ⌃n ⌃p", L("keys.select")), .init("⏎", L("keys.run")), .init("Esc", L("keys.close")), .init(":", L("keys.commands_only"))]
        case .prompt:
            return [.init("⏎", L("keys.confirm")), .init("Esc", L("keys.cancel")), .init("a/b/name", L("keys.in_folders")), .init("dir/", L("keys.folder"))]
        case .filter:
            return [.init("⏎", L("keys.keep_filter")), .init("↑ ↓", L("keys.move")), .init("Esc", L("keys.clear")), .init("n N", L("keys.next_prev_after"))]
        case .confirm:
            return [.init("y ⏎", L("keys.confirm")), .init("n Esc", L("keys.cancel"))]
        case .help:
            return [.init("any key", L("keys.close"))]
        case .explorer, .reader, .preview, .sidebar, .home, .hover, .books:
            return []
        }
    }

    /// Which-key completions for a pending key sequence, or nil when the
    /// default legend applies.
    static func pendingItems(_ p: VimPendingInfo, extras: Extras) -> [LegendItem]? {
        let leader = displayLeader(extras.leader)
        if p.awaiting == .mapping || p.display == leader || p.display == extras.leader {
            let maps = extras.leaderMaps.map { LegendItem(leader + $0.keys, describeRhs($0.label)) }
            if p.display == leader || p.display == extras.leader {
                return maps.isEmpty ? [.init("\(leader)…", L("keys.no_leader_mappings"))] : maps
            }
            return [.init(p.display + "…", L("keys.mapping")), .init("Esc", L("keys.cancel"))]
        }
        switch p.awaiting {
        case .gPrefix: return vimG
        case .zPrefix: return vimZ
        case .bigZPrefix: return vimBigZ
        case .register: return registers
        case .markSet: return [.init("a–z", L("keys.set_mark")), .init("A–Z", L("keys.file_mark"))]
        case .markJump:
            return [
                .init("a–z", L("keys.to_mark")), .init("' `", L("keys.previous_spot")), .init("< >", L("keys.last_selection")),
                .init(".", L("keys.last_change")), .init("^", L("keys.last_insert")), .init("[ ]", L("keys.last_change_yank")),
            ]
        case .findChar: return [.init("{char}", L("keys.target")), .init("; ,", L("keys.repeat_after"))]
        case .replaceChar: return [.init("{char}", L("keys.replace_with")), .init("Esc", L("keys.cancel"))]
        case .textObject: return textObjects
        case .macroRecord: return [.init("a–z", L("keys.record_into")), .init("A–Z", L("keys.append_to"))]
        case .macroPlay: return [.init("a–z", L("keys.play")), .init("@", L("keys.repeat_last")), .init(":", L("keys.repeat_ex_command"))]
        case .bracket: return [.init("[( [{", L("keys.unmatched_open")), .init("]) ]}", L("keys.unmatched_close")), .init("]p [p", L("keys.put"))]
        case .motion:
            var out = operatorMotions
            if let op = p.op {
                let k = op.keys
                out.insert(.init(k.count == 1 ? k + k : k + String(k.last!), L("keys.whole_line")), at: 0)
            }
            return out
        case .mapping, .none:
            if let n = p.count, p.op == nil {
                return [
                    .init("\(n)j \(n)k", L("keys.count.lines", n)), .init("\(n)w", L("keys.count.words", n)), .init("\(n)dd", L("keys.count.delete", n)),
                    .init("\(n)G", L("keys.count.line", n)), .init("\(n)x", L("keys.count.chars", n)), .init("\(n).", L("keys.count.repeat", n)),
                ]
            }
            return nil
        }
    }

    /// `<Space>` → `␣`; other leaders as typed.
    public static func displayLeader(_ leader: String) -> String {
        leader == "<Space>" ? "␣" : leader
    }

    /// Friendly description of a mapping rhs.
    public static func describeRhs(_ rhs: String) -> String {
        if rhs.hasPrefix(":") {
            var body = String(rhs.dropFirst())
            if body.hasSuffix("<CR>") { body = String(body.dropLast(4)) }
            let name = String(body.prefix(while: { $0.isLetter }))
            let known: [String: String] = [
                "w": L("keys.rhs.save"), "write": L("keys.rhs.save"), "q": L("keys.close"), "quit": L("keys.close"),
                "wq": L("keys.close"), "x": L("keys.close"),
                "noh": L("keys.rhs.clear_search"), "nohlsearch": L("keys.rhs.clear_search"), "reg": L("keys.registers"),
                "marks": L("keys.marks"), "zen": L("keys.rhs.zen"),
            ]
            if let k = known[name], body == name { return k }
            return ":" + body
        }
        return rhs.count > 14 ? String(rhs.prefix(13)) + "…" : rhs
    }
}

public extension CommandLegend {
    /// Canvas keys in Reading (SPEC-PARTE2 §5a–6): `e` edit first — the
    /// way in is what a reader looks for; `-` is the explorer everywhere;
    /// zoom lives on `+ = zi ⌘+`, `_ zo ⌘-`, fit on `0 zf`.
    static var canvasItems: [LegendItem] { [
        LegendItem("e i", L("keys.edit"), .keys("e"), tip: L("keys.tip.canvas_edit")),
        LegendItem("-", L("keys.explorer"), .keys("-"), tip: L("keys.tip.canvas_explorer")),
        LegendItem("hjkl", L("keys.pan")),
        LegendItem("+ = zi", L("keys.zoom_in"), .keys("+"), tip: L("keys.tip.zoom_in")),
        LegendItem("_ zo", L("keys.zoom_out"), .keys("_"), tip: L("keys.tip.zoom_out")),
        LegendItem("0 zf", L("keys.fit"), .keys("0"), tip: L("keys.tip.fit")),
        LegendItem("Tab", L("keys.next_node"), .keys("Tab")),
    ] }

    /// Canvas keys in Edit (SPEC-PARTE2 §6): creating comes first.
    static var canvasEditItems: [LegendItem] { [
        LegendItem("a", L("keys.new_card"), .keys("a"), tip: L("keys.tip.new_card")),
        LegendItem("f", L("keys.add_note"), .keys("f")),
        LegendItem("HJKL", L("keys.move")),
        LegendItem("d", L("keys.delete")),
        LegendItem("-", L("keys.explorer"), .keys("-"), tip: L("keys.tip.canvas_explorer")),
        LegendItem("Esc", L("keys.reading"), tip: L("keys.tip.canvas_reading")),
        LegendItem("+ _ 0", L("keys.zoom_fit"), tip: L("keys.tip.zoom_fit")),
        LegendItem("hjkl", L("keys.pan")),
    ] }

    /// Board keys in Reading / Edit: `-` is the explorer here too.
    /// One status bar for a view with its own keys (a project view): the
    /// context's keys first, then the global keys they do not repeat; the
    /// line fits what it can and puts the rest under `⋯`.
    static func merged(context: [LegendItem], global: [LegendItem]) -> [LegendItem] {
        let taken = Set(context.map(\.keys))
        return context + global.filter { !taken.contains($0.keys) }
    }

    static var boardItems: [LegendItem] { [
        LegendItem("-", L("keys.explorer"), .keys("-"), tip: L("keys.tip.board_explorer")),
        LegendItem("hjkl", L("keys.card_lane")),
        LegendItem("HJKL", L("keys.move_card")),
    ] }
}
