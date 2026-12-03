import SwiftUI
import LumiKit
import LumiUI

// The project sheet (SPEC-PROJECTS §4; keys SPEC-KEYMAP §3.1, §4.3):
// `Space P p/b/l/s/r/i/g`, `Space n p/s/m/e/i`, `:projeto :backlog
// :sprint :roadmap :issues :relatorios` and the palette open it over the
// shell like the agenda. Server books send every op to the executor;
// local books plan here over the book's files (inline frontmatter) and
// write through the live path (an open editor gets one lumi:op
// transaction).

/// The open book as a `ProjectBackend`.
@MainActor
final class AppProjectBackend: ProjectBackend {
    weak var app: AppState?
    let source: ExplorerModel.Source
    private var scanned: [String]?

    init(app: AppState, source: ExplorerModel.Source) {
        self.app = app
        self.source = source
    }

    var today: String { PMDate.today() }
    var wikiLinks: Bool { app?.preferences.linkFormat == .wiki }
    var canWrite: Bool { app?.can("note.create") ?? false }

    func notePaths() -> [String] {
        guard let app else { return [] }
        switch source {
        case let .local(root):
            if let scanned { return scanned }
            let p = LinkOps.scanLocalBook(root: root).paths
            scanned = p
            return p
        case .remote:
            return app.remoteVaultsStore.notes.map(\.path)
        case .none:
            return []
        }
    }

    func runMulti(_ op: String, args: JV) async throws -> JV? {
        guard let app else { throw ProjectError("Livro fechado.") }
        let write = !["project.list", "project.status", "roadmap.read", "issue.list"].contains(op)
        switch source {
        case let .local(root):
            let r = await app.runLocalMultiOp(op, args: args, root: root, bookName: app.openBook?.name ?? "", live: true,
                                               settings: app.bookSettings)
            if write { scanned = nil }
            switch r {
            case let .success(v): return v
            case let .failure(m): throw ProjectError(m)
            }
        case let .remote(vaultID):
            if write, !app.requireOnline("editar o projeto") { throw ProjectError("Sem conexão: tente de novo.", code: "offline") }
            let v = try await app.runProjectExecutor(vaultID: vaultID, OpCall(op: op, args: args))
            if write { await app.refreshRemoteListing(vaultID) }
            return v
        case .none:
            throw ProjectError("Abra um livro primeiro.")
        }
    }

    func runNote(_ op: String, path: String, args: JV) async throws -> JV? {
        guard let app else { throw ProjectError("Livro fechado.") }
        switch source {
        case .local:
            guard let text = app.liveNoteText(path) else { throw ProjectError("Nota não encontrada: \(path)", code: "not_found") }
            let ctx = OpsLive.context(kind: AppState.opKind(path, text: text), frontmatter: "inline", meta: Ops.readFrontmatter(GS(text)))
            app.bookSettings.fill(ctx)
            let out: OpOutput
            do { out = try Ops.run(op, GS(text), args, ctx) } catch let e as OpError { throw ProjectError(e) }
            var after = try OpsEdits.applyWire(text, out.edits)
            if let m = out.meta, !m.isEmpty {
                let c = OpCtx(kind: "markdown", frontmatter: "inline", meta: Ops.readFrontmatter(GS(after)), today: ctx.today, seed: ctx.seed)
                let mo = try Ops.run("note.meta.set", GS(after), m.jv, c)
                after = try OpsEdits.applyWire(after, mo.edits)
            }
            if after != text {
                let edits = TextDiff.edit(from: text, to: after).map { [$0] } ?? []
                guard app.applyNoteEdits(path, edits, before: text) else { throw ProjectError("A nota mudou; tente de novo: \(path)", code: "conflict") }
            }
            return out.result
        case let .remote(vaultID):
            guard let id = app.remoteNoteID(path) else { throw ProjectError("Nota não encontrada: \(path)", code: "not_found") }
            let v = try await app.runProjectExecutor(vaultID: vaultID, OpCall(op: op, note: id, args: args))
            if op == "note.meta.set" { await app.remoteVaultsStore.refreshFrontmatter(noteID: id) }
            return v
        case .none:
            throw ProjectError("Abra um livro primeiro.")
        }
    }

    func frontmatter(_ path: String) async -> JV? {
        guard let app else { return nil }
        switch source {
        case .local:
            return app.liveNoteText(path).flatMap { Ops.readFrontmatter(GS($0)) }
        case let .remote(vaultID):
            guard let id = app.remoteNoteID(path),
                  let c = try? await app.remoteVaultsStore.apiClient.getNoteContent(vaultID: vaultID, noteID: id),
                  let fm = c.frontmatter else { return nil }
            return AppProjectBackend.jv(fm)
        case .none:
            return nil
        }
    }

    func body(_ path: String) async -> String? {
        guard let app else { return nil }
        switch source {
        case .local:
            return app.liveNoteText(path).map(ProjectText.stripFrontmatter)
        case let .remote(vaultID):
            guard let id = app.remoteNoteID(path) else { return nil }
            return try? await app.remoteVaultsStore.apiClient.getNoteContent(vaultID: vaultID, noteID: id).body
        case .none:
            return nil
        }
    }

    nonisolated static func jv(_ v: AuditJSONValue) -> JV {
        switch v {
        case let .string(s): return .str(s)
        case let .number(n): return .num(n)
        case let .bool(b): return .bool(b)
        case .null: return .null
        case let .array(a): return .arr(a.map(jv))
        case let .object(o): return .obj(pairs: o.keys.sorted().map { (GS($0), jv(o[$0]!)) })
        }
    }
}

/// What the shell asked for when opening the sheet.
struct ProjectOpenRequest {
    var view: ProjectViewKind = .home
    var plan = false
    var create: ProjectCreateKind?
}

extension AppState {
    /// One op on the executor; its result (throws ProjectError).
    func runProjectExecutor(vaultID: UUID, _ call: OpCall) async throws -> JV? {
        do {
            let r = try await opsExecutor.run(vaultID: vaultID, ops: [call], idempotencyKey: ULID.make(), linkStyle: preferences.linkFormat)
            if let e = r.firstError { throw ProjectError(e) }
            return r.results.first?.result
        } catch let e as ProjectError {
            throw e
        } catch {
            throw ProjectError(Self.opsTransportMessage(error), code: "transport")
        }
    }

    // MARK: Open / close

    func openProjects(_ req: ProjectOpenRequest) {
        guard openBook != nil else {
            showToast("Abra um livro para ver os projetos", tone: .warning)
            return
        }
        if case .remote = explorer.source, req.create != nil || req.plan, !requireOnline("editar o projeto") { return }
        if showFloatingExplorer { closeFloatingExplorer(restore: false) }
        if dates.isOpen { closeDates() }
        if let m = projectSheet {
            // Already open: switch view or open the dialog.
            if let c = req.create { m.beginCreate(c) } else { m.run { await $0.show(req.view, plan: req.plan) } }
            return
        }
        let m = ProjectSheetModel(backend: AppProjectBackend(app: self, source: explorer.source))
        m.onClose = { [weak self] in self?.closeProjects() }
        m.onFlash = { [weak self] f in self?.showToast(f.text, tone: f.warn ? .warning : .success) }
        m.onOpen = { [weak self] path, split in self?.openFromProjects(path, split: split) }
        m.onCreated = { [weak self] _ in
            guard let self else { return }
            if case .local = self.explorer.source { self.explorer.rescanLocal() }
        }
        withMotion(.standard) { projectSheet = m }
        let want = lastProjectPath[openBook?.id ?? ""]
            ?? openNotePath.flatMap { notePath in want(for: notePath) }
        Task { @MainActor in
            await m.start(want: want, view: req.view, plan: req.plan, create: req.create)
            if let p = m.path, let id = openBook?.id { lastProjectPath[id] = p }
        }
    }

    /// The project folder that holds the open note (a cheap guess before
    /// project.list: the deepest ancestor with a project.md).
    private func want(for notePath: String) -> String? {
        let paths = Set(explorer.tree.allNotes.map(\.path))
        var dir = NoteTree.dirOf(notePath)
        while true {
            let p = dir.isEmpty ? "project.md" : dir + "/project.md"
            if paths.contains(p) { return p }
            if dir.isEmpty { return nil }
            dir = NoteTree.dirOf(dir)
        }
    }

    func closeProjects() {
        if let p = projectSheet?.path, let id = openBook?.id { lastProjectPath[id] = p }
        withMotion(.fast) { projectSheet = nil }
    }

    private func openFromProjects(_ path: String, split: Bool) {
        closeProjects()
        if split, isNoteOpen {
            openNoteIn(path, where: .vsplit, from: focusedLeaf)
        } else if !openNote(atPath: path) {
            showToast("Nota não encontrada: \(path)", tone: .warning)
        }
    }

    // MARK: Keys

    /// Keys while the sheet shows (the NSEvent monitor; text fields keep
    /// their own typing).
    func handleProjectKey(_ k: KeyStroke) -> Bool {
        guard let m = projectSheet else { return false }
        if k.command { return false }
        let key: String
        switch k.special {
        case .escape: key = "Escape"
        case .enter: key = "Enter"
        case .down: key = "Down"
        case .up: key = "Up"
        case .left: key = "Left"
        case .right: key = "Right"
        case .some: return true
        case nil:
            guard let c = k.chars else { return true }
            key = c == " " ? "Space" : c
        }
        _ = m.handleKey(key, command: false, shift: Self.shiftHeld)
        // The sheet is modal: nothing reaches the shell behind it.
        return true
    }

    // MARK: Ex

    /// `:projeto`, `:backlog`, `:sprint`, `:roadmap`, `:issues`, `:relatorios`.
    func performProjectEx(_ name: String) -> Bool {
        guard let (v, plan) = ProjectViewKind.fromEx(name) else { return false }
        openProjects(ProjectOpenRequest(view: v, plan: plan))
        return true
    }
}

/// The sheet over the shell (like DatesHost).
struct ProjectHost: View {
    let model: ProjectSheetModel
    @Environment(\.theme) private var theme

    var body: some View {
        ProjectSheetView(model: model)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.border.opacity(0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(theme.isDark ? 0.45 : 0.18), radius: 24, y: 8)
            .frame(maxWidth: 1200, maxHeight: 860)
            .padding(.horizontal, 40).padding(.vertical, 44)
    }
}
