import Foundation

// Waves N4 and N5 of SPEC-NAVEGACAO-PROJETOS on the Mac: the Roadmap over
// `roadmap.read` with the pane's shared cursor (§2, §2.1), and the polish
// of §7 / §8: the grouping picker (`s g`), `s s` (save the filter as the
// project's default), Lista `h` / `l` folds and the one-release `v` notice.

/// The grouping picker (`s g`, §7): categoria · nenhum · projeto · tipo ·
/// ciclo · pai. Keys of the `picker` context (§6.4).
public struct P2GroupPicker: Equatable, Sendable {
    public var query = ""
    public var typing = false
    public var cursor = 0

    public init(on g: P2Group) { cursor = P2Group.allCases.firstIndex(of: g) ?? 0 }

    public static func label(_ g: P2Group) -> String { L("projects2.groupby." + g.rawValue) }

    public var rows: [P2Group] {
        let q = P2ViewPicker.fold(query).split(whereSeparator: \.isWhitespace)
        guard !q.isEmpty else { return P2Group.allCases }
        return P2Group.allCases.filter { g in let l = P2ViewPicker.fold(Self.label(g)); return q.allSatisfy { l.contains($0) } }
    }
}

extension P2ViewModel {
    static let headerPrefix = "h:"

    // MARK: Roadmap: the read

    /// Read the roadmap (`roadmap.read`): the executor on a bound book, the
    /// local model-2 planner on a local one; when the backend has no v2
    /// answer, the same planner over the loaded book.
    public func loadRoadmap() async {
        let args = JV.obj(pairs: [("project", .str(GS(scope.isEmpty ? "all" : scope)))])
        var data: P2RoadmapData?
        if let r = try? await backend.runMulti("roadmap.read", args: args) { data = P2RoadmapData.from(r) }
        if data == nil, let book { data = P2RoadmapData.from(try? book.planRoadmapRead(args).result) }
        roadmap = data ?? P2RoadmapData()
        guard view == .roadmap else { return }
        rebuild()
        syncPanel()
    }

    /// Read again when the Roadmap is the view (a switch, a write, a restore).
    func refreshRoadmapIfShown() {
        guard view == .roadmap else { return }
        Task { @MainActor [weak self] in await self?.loadRoadmap() }
    }

    // MARK: Roadmap: the cursor

    /// The shared cursor on the bars (§2.1): the cursor issue when it has a
    /// bar, else its nearest ancestor with one (an epic), else the first.
    func settleRoadCursor() {
        // not read yet: the cursor issue waits for the bars
        guard roadmap != nil else { return }
        let want = sharedCursor.flatMap { $0.shown == cursorPath ? $0.issue : nil } ?? cursorPath ?? ""
        let c = view.cursor(shared: want, visible: roadBars.map(\.path), ancestors: roadAncestors(want))
        cursorPath = c.isEmpty ? nil : c
        sharedCursor = !want.isEmpty && c != want ? (cursorPath, want) : nil
    }

    func roadAncestors(_ path: String) -> [String] {
        var out: [String] = []
        var seen: Set<String> = [path]
        var cur = offBody[path]?.parent
        while let p = cur, !seen.contains(p) {
            seen.insert(p)
            out.append(p)
            cur = offBody[p]?.parent
        }
        return out
    }

    func roadMove(_ n: Int) {
        let ids = roadBars.map(\.path)
        guard !ids.isEmpty else { return }
        let i = cursorPath.flatMap { ids.firstIndex(of: $0) } ?? 0
        let j = min(max(0, i + n), ids.count - 1)
        // an edge: the body shakes, the cursor stays (§3.2)
        if j == i, n != 0, cursorPath != nil {
            refuse()
            return
        }
        cursorPath = ids[j]
    }

    /// The bar under the cursor.
    public var roadBar: P2RoadBar? { cursorPath.flatMap { p in roadBars.first { $0.path == p } } }

    // MARK: Roadmap: zoom, today, dates

    func roadZoomTo(_ dir: String) {
        let z: RoadmapZoom = dir == "in" ? .weeks : .months
        guard z != roadZoom else { return }
        roadZoom = z
    }

    func roadTodayJump() { roadToday &+= 1 }

    /// `h` / `l` (both dates) and `H` / `L` (the end): one write of the
    /// issue's dates by a day (a week in the months zoom), `u` undoes it.
    func roadShift(edge: String, n: Int) {
        guard let bar = roadBar else { return }
        guard bar.kind == .issue, let i = roadmap?.issues.firstIndex(where: { $0.path == bar.path }), let issue = roadmap?.issues[i] else {
            refuse(L("projects2.notice.release_dates"))
            return
        }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        let ch = P2Roadmap.shift(issue, edge: edge, days: n * (roadZoom == .months ? 7 : 1))
        guard !ch.isEmpty else { refuse(); return }
        // optimistic: the bar moves at once, the read confirms it
        if let s = ch["start"] { roadmap?.issues[i].start = s }
        if let d = ch["due"] { roadmap?.issues[i].due = d }
        rebuild()
        let calls = ch.keys.sorted().map { k in call("issue.set", [("issue", .str(GS(bar.path))), ("field", .str(GS(k))), ("value", .str(GS(ch[k]!)))]) }
        let text = L("projects2.toast.road_moved", bar.key.isEmpty ? bar.title : bar.key)
        lastWrite = Task { @MainActor [weak self] in await self?.write(calls, text, select: bar.path) }
    }

    // MARK: Lista folds (§7)

    /// Folded group headers are stops of their own (an open group's rows
    /// are its stops), so a folded group can be reached and opened.
    var listStops: [String] {
        lines.compactMap { l in
            if case .header = l.kind { return l.folded ? l.id : nil }
            return l.selectable ? l.row?.path : nil
        }
    }

    func listMove(_ n: Int) -> Bool {
        guard lines.contains(where: { $0.folded }) else { return false }
        let stops = listStops
        guard !stops.isEmpty else { return true }
        let i = cursorPath.flatMap { stops.firstIndex(of: $0) } ?? 0
        cursorPath = stops[min(max(0, i + n), stops.count - 1)]
        if selecting, let p = cursorPath, !p.hasPrefix(Self.headerPrefix) { selected.insert(p) }
        return true
    }

    /// `h` folds the group under the cursor (the cursor rests on its
    /// header), `l` opens a folded one; at the root (no grouping, or a
    /// folded header) `h` refuses with "primeiro nível".
    func listFold(_ op: String) {
        guard let p = cursorPath else { return }
        if p.hasPrefix(Self.headerPrefix) {
            let gid = String(p.dropFirst(Self.headerPrefix.count))
            if op == "close" {
                refuse(L("projects2.edge.top_level"))
                return
            }
            collapsedGroups.remove(gid)
            rebuild()
            if let first = lines.first(where: { $0.id.hasPrefix(gid + "|") && $0.selectable }) { cursorPath = first.row?.path }
            onStateChange?()
            return
        }
        guard let line = lines.first(where: { $0.row?.path == p && $0.selectable }), let bar = line.id.firstIndex(of: "|"),
              group != .none else {
            if op == "close" { refuse(L("projects2.edge.top_level")) }
            return
        }
        guard op != "open" else { return }   // an open group: nothing to open
        let gid = String(line.id[..<bar])
        collapsedGroups.insert(gid)
        cursorPath = Self.headerPrefix + gid
        rebuild()
        onStateChange?()
    }

    // MARK: the grouping picker (`s g`, §7)

    func openGroupPicker() {
        guard view == .list else {
            say(L("projects2.notice.group_list_only"))
            return
        }
        groupPicker = P2GroupPicker(on: group)
    }

    public func closeGroupPicker() { groupPicker = nil }

    public func pickGroup(_ g: P2Group) {
        groupPicker = nil
        guard g != group else { return }
        group = g
        collapsedGroups = []
        rebuild()
        onStateChange?()
        onFlash?(L("projects2.toast.group", L("projects2.group." + g.rawValue)), false, nil)
    }

    func groupPickerKey(_ tok: String, text: String?) -> Bool {
        guard var p = groupPicker else { return false }
        let query = p.typing || !p.query.isEmpty
        let rows = p.rows
        switch ProjNavPickerKeys.command(tok, query: query) {
        case "palette.next": p.cursor = min(rows.count - 1, p.cursor + 1)
        case "palette.prev": p.cursor = max(0, p.cursor - 1)
        case "cursor.bottom": p.cursor = rows.count - 1
        case "palette.run":
            if rows.indices.contains(p.cursor) { pickGroup(rows[p.cursor]) } else { groupPicker = nil }
            return true
        case "picker.clear":
            p.query = ""
            p.typing = false
        case "palette.close":
            groupPicker = nil
            return true
        case "project.fold":
            break   // no group headers here
        default:
            if tok == "<BS>" {
                if !p.query.isEmpty { p.query.removeLast() } else { p.typing = false }
            } else if tok == "/", !query {
                p.typing = true
            } else if let t = text, t.count == 1, !t.unicodeScalars.contains(where: { $0.value < 32 }) {
                p.query += t
                p.cursor = 0
            }
        }
        p.cursor = max(0, min(p.cursor, p.rows.count - 1))
        groupPicker = p
        return true
    }

    // MARK: `s s` (§7)

    /// The current filter becomes the project's default: one
    /// `note.meta.set` of the project note's `filter` (needs note.write).
    func saveFilter() {
        guard !scope.isEmpty, project != nil else {
            refuse(L("projects2.notice.no_project_note"))
            return
        }
        guard canWrite else { onFlash?(L("projects2.toast.read_only"), true, nil); return }
        let q = query.trimmingCharacters(in: .whitespaces)
        let args: JV = q.isEmpty ? .obj(["unset": .strs(["filter"])]) : .obj(["set": .obj(pairs: [("filter", .str(GS(q)))])])
        let text = q.isEmpty ? L("projects2.toast.filter_cleared") : L("projects2.toast.filter_saved")
        let call = ProjectVerbCall(op: "note.meta.set", note: scope, args: args)
        lastWrite = Task { @MainActor [weak self] in await self?.write([call], text) }
    }

    // MARK: one-release notices (§8)

    /// A margin notice that fires once per device.
    func sayOnce(_ key: String, _ text: String) {
        guard let d = onceStore else { return }
        let k = "lumi.notice.once." + key
        guard !d.bool(forKey: k) else { return }
        d.set(true, forKey: k)
        say(text)
    }
}
