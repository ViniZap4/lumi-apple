import SwiftUI
import LumiKit
import LumiUI
#if canImport(AppKit)
import AppKit
#endif

/// Book settings → Federação (M2): where this book's data goes. Every
/// member sees the links (LGPD notice); mirror invites (with the M3
/// publish consent) need `vault.federate` (+ `vault.manage` to publish).
struct FederationsSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @State private var links: [FederationLink] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showInvite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("FEDERAÇÃO")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.accent)
                Spacer()
                if canInvite {
                    Button { showInvite = true } label: { Label("Convidar espelho…", systemImage: "plus.circle") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(theme.primary)
                }
            }
            if appState.remoteVaultsStore.selectedVaultIsMirror {
                Text("Este livro é um espelho somente leitura neste servidor.")
                    .font(.callout)
                    .foregroundStyle(theme.textDim)
            }
            if loading {
                ProgressView().controlSize(.small)
            } else if let error {
                Text(error).font(.callout).foregroundStyle(theme.error)
            } else if links.isEmpty {
                Text("Este livro não está federado com outro servidor.")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(theme.textDim)
            } else {
                ForEach(links) { row($0) }
            }
        }
        .task { await load() }
        .sheet(isPresented: $showInvite) {
            MirrorInviteSheet(canPublish: appState.can("vault.manage"))
                .environment(appState)
                .environment(\.theme, theme)
        }
    }

    private var canInvite: Bool {
        appState.can("vault.federate") && !appState.remoteVaultsStore.selectedVaultIsMirror
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            links = try await appState.remoteVaultsStore.federations()
            error = nil
        } catch {
            self.error = "não foi possível carregar a federação — \(appState.describe(error))"
        }
    }

    @ViewBuilder
    private func row(_ l: FederationLink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: l.isMirror ? "rectangle.on.rectangle" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(theme.textDim)
                Text(FederationCopy.role(l)).font(.callout.weight(.semibold)).foregroundStyle(theme.text)
                Text(FederationCopy.status(l))
                    .font(.caption)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill((l.status == "active" && !l.paused ? theme.info : theme.warning).opacity(0.16)))
                    .foregroundStyle(l.status == "active" && !l.paused ? theme.info : theme.warning)
            }
            Text(l.peerURL).font(.caption.monospaced()).foregroundStyle(theme.textDim).textSelection(.enabled)
            let facts = [FederationCopy.lag(l), FederationCopy.pendingDeletes(l), FederationCopy.integrity(l),
                         l.lastContactAt.map { "último contato " + FederationCopy.relative($0) },
                         l.publish.flatMap { $0.allowed ? "publica " + $0.scopeLabel + ($0.index ? " · indexável" : "") : nil }]
                .compactMap { $0 }
            if !facts.isEmpty {
                Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(theme.textDim)
            }
            if let warn = FederationCopy.erasureWarning(l) {
                Label(warn, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(theme.warning)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.text.opacity(0.04)))
    }
}

/// Mirror invite (M1–M3): one-way read-only copy on another server,
/// optionally a publish mirror. Publishing needs explicit consent (LGPD):
/// the scope is spelled out, indexing is off by default.
struct MirrorInviteSheet: View {
    let canPublish: Bool
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    enum ScopeChoice: String, CaseIterable, Identifiable {
        case flagged, all, folder
        var id: String { rawValue }
        var label: String {
            switch self {
            case .flagged: return "Só notas marcadas (Publicar)"
            case .all: return "O livro inteiro"
            case .folder: return "Uma pasta"
            }
        }
    }

    @State private var serverHint = ""
    @State private var publish = false
    @State private var scope: ScopeChoice = .flagged
    @State private var folder = ""
    @State private var index = false
    @State private var consent = false
    @State private var submitting = false
    @State private var error: String?
    @State private var created: FederationInvite?

    private var policy: PublishPolicy? {
        guard publish else { return nil }
        let wire: PublishPolicy.Scope = switch scope {
        case .flagged: .flagged
        case .all: .all
        case .folder: .folder(folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")))
        }
        return PublishPolicy(allowed: true, scope: wire.wire, index: index)
    }

    private var canSubmit: Bool {
        guard !submitting, created == nil else { return false }
        guard publish else { return true }
        if scope == .folder, folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).isEmpty { return false }
        return canPublish && consent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Convidar um espelho").font(.headline)
            Text("Um espelho é uma cópia somente leitura deste livro em outro servidor, atualizada a partir daqui.")
                .font(.callout).foregroundStyle(theme.textDim)
            TextField("Servidor do espelho (opcional)", text: $serverHint)
                .textFieldStyle(.roundedBorder)
            Toggle("Publicar na web (leitura pública, sem login)", isOn: $publish)
                .disabled(!canPublish)
            if !canPublish {
                Text("Publicar exige a permissão vault.manage.").font(.caption).foregroundStyle(theme.textDim)
            }
            if publish, let policy {
                Picker("O que publicar", selection: $scope) {
                    ForEach(ScopeChoice.allCases) { Text($0.label).tag($0) }
                }
                if scope == .folder {
                    TextField("pasta (ex.: publico/)", text: $folder).textFieldStyle(.roundedBorder)
                }
                Toggle("Permitir indexação por mecanismos de busca", isOn: $index)
                Text(FederationCopy.publishConsent(policy))
                    .font(.callout)
                    .foregroundStyle(theme.text)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.warning.opacity(0.10)))
                Toggle("Entendo e autorizo esta publicação", isOn: $consent)
            }
            if let error { Text(error).font(.callout).foregroundStyle(theme.error) }
            if let created {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Convite criado. Envie este código ao administrador do servidor espelho:")
                        .font(.callout)
                    HStack {
                        Text(created.token).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
                        Spacer()
                        Button("Copiar") { copy(created.token) }
                    }
                }
            }
            HStack {
                Spacer()
                Button(created == nil ? "Cancelar" : "Fechar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if created == nil {
                    Button(submitting ? "Criando…" : "Criar convite") { Task { await submit() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmit)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(theme.background)
        .onChange(of: publish) { _, _ in consent = false }
        .onChange(of: scope) { _, _ in consent = false }
        .onChange(of: index) { _, _ in consent = false }
    }

    private func submit() async {
        submitting = true
        defer { submitting = false }
        do {
            let hint = serverHint.trimmingCharacters(in: .whitespaces)
            created = try await appState.remoteVaultsStore.createMirrorInvite(
                FederationInviteRequest(mode: "mirror", serverURLHint: hint.isEmpty ? nil : hint, publish: policy))
            error = nil
        } catch let e {
            if case let .server(_, code, detail) = e, code == "validation" || code == "validation_failed" {
                error = detail ?? "convite inválido"
            } else if case .server(403, _, _) = e {
                error = "sem permissão para federar este livro"
            } else {
                error = appState.describe(e)
            }
        }
    }

    private func copy(_ s: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }
}
