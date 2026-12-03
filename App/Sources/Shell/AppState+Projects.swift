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
final class AppProjectBackend: ProjectUndoable {
    weak var app: AppState?
    let source: ExplorerModel.Source
    private var scanned: [String]?
    /// The last write's undo token: a server changeset id, or
    /// `local:<id>` (a local changeset kept by the app).
    private var lastUndo: String?

    func takeUndo() -> String? {
        defer { lastUndo = nil }
        return lastUndo
    }

    func revert(_ token: String) async throws {
        guard let app else { throw ProjectError("Livro fechado.") }
        try await app.revertProjectWrite(token, source: source)
        scanned = nil
    }

    func runBatch(_ calls: [ProjectVerbCall]) async throws -> [JV?] {
        guard let app else { throw ProjectError("Livro fechado.") }
        switch source {
        case let .local(root):
            let r = try await app.runLocalProjectBatch(calls, root: root)
            scanned = nil
            lastUndo = r.token
            return r.results
        case let .remote(vaultID):
            if !app.requireOnline("editar o projeto") { throw ProjectError("Sem conexão: tente de novo.", code: "offline") }
            let ops = calls.map { OpCall(op: $0.op, note: $0.note.map { app.remoteNoteID($0) ?? $0 }, args: $0.args) }
            let (results, cs) = try await app.runProjectExecutorBatch(vaultID: vaultID, ops)
            lastUndo = cs
            await app.refreshRemoteListing(vaultID)
            return results
        case .none:
            throw ProjectError("Abra um livro primeiro.")
        }
    }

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
            var applied: LocalOpPlan?
            let r = await app.runLocalMultiOp(op, args: args, root: root, bookName: app.openBook?.name ?? "", live: true,
                                               settings: app.bookSettings, onApplied: { applied = $0 })
            if write { scanned = nil }
            if write, let applied { lastUndo = app.recordLocalChangeset(applied) }
            switch r {
            case let .success(v): return v
            case let .failure(m): throw ProjectError(m)
            }
        case let .remote(vaultID):
            if write, !app.requireOnline("editar o projeto") { throw ProjectError("Sem conexão: tente de novo.", code: "offline") }
            if write {
                let (results, cs) = try await app.runProjectExecutorBatch(vaultID: vaultID, [OpCall(op: op, args: args)])
                lastUndo = cs
                await app.refreshRemoteListing(vaultID)
                return results.first ?? nil
            }
            return try await app.runProjectExecutor(vaultID: vaultID, OpCall(op: op, args: args))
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
                lastUndo = app.recordLocalChangeset(LocalOpPlan(rewrites: [.init(path: path, before: text, after: after, edits: edits, inverse: [])]))
            }
            return out.result
        case let .remote(vaultID):
            guard let id = app.remoteNoteID(path) else { throw ProjectError("Nota não encontrada: \(path)", code: "not_found") }
            let read = ["sprint.status", "board.read", "outline", "structure"].contains(op)
            if read { return try await app.runProjectExecutor(vaultID: vaultID, OpCall(op: op, note: id, args: args)) }
            let (results, cs) = try await app.runProjectExecutorBatch(vaultID: vaultID, [OpCall(op: op, note: id, args: args)])
            lastUndo = cs
            if op == "note.meta.set" { await app.remoteVaultsStore.refreshFrontmatter(noteID: id) }
            return results.first ?? nil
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

    /// Ops in ONE executor request (one changeset): results and the
    /// changeset id.
    func runProjectExecutorBatch(vaultID: UUID, _ calls: [OpCall]) async throws -> ([JV?], String?) {
        do {
            let r = try await opsExecutor.run(vaultID: vaultID, ops: calls, idempotencyKey: ULID.make(), linkStyle: preferences.linkFormat)
            if let e = r.firstError { throw ProjectError(e) }
            return (r.results.map(\.result), r.changesetID)
        } catch let e as ProjectError {
            throw e
        } catch {
            throw ProjectError(Self.opsTransportMessage(error), code: "transport")
        }
    }

    // MARK: Open / close

    /// `Space P …`, `Space n …`, the palette: navigate to the project
    /// note (its tab) or open a create dialog.
    func openProjects(_ req: ProjectOpenRequest) {
        if dates.isOpen { closeDates() }
        if let c = req.create {
            openProjectCreate(c)
        } else {
            navigateToProject(view: req.view, plan: req.plan)
        }
    }

    func closeProjects() {
        withMotion(.fast) { projectSheet = nil }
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
        // The dialog is modal: nothing reaches the shell behind it.
        return true
    }

    // MARK: Ex

    /// `:projeto`, `:backlog`, `:sprint`, `:roadmap`, `:issues`, `:relatorios`.
    func performProjectEx(_ name: String) -> Bool {
        let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first, let (v, plan) = ProjectViewKind.fromEx(first) else { return false }
        // `:sprint close` closes the current sprint (its tab, the confirm).
        if v == .sprint, parts.count > 1, parts[1].trimmingCharacters(in: .whitespaces) == "close" {
            navigateToProject(view: .sprint)
            if let m = projectPanes[focusedLeaf] { m.run { await $0.quickClose() } }
            return true
        }
        // `:roadmap months|weeks`.
        if v == .roadmap, parts.count > 1, let m = projectPanes[focusedLeaf] {
            m.zoom = parts[1].hasPrefix("m") ? .months : .weeks
        }
        openProjects(ProjectOpenRequest(view: v, plan: plan))
        return true
    }
}

/// The create dialog over the shell (no project pane in focus).
struct ProjectHost: View {
    let model: ProjectSheetModel

    var body: some View {
        ProjectCreateOverlay(model: model)
            .padding(.horizontal, 40).padding(.vertical, 60)
    }
}
