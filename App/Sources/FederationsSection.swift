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
                Text(L("federation.section.title"))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.toneText("accent"))
                Spacer()
                if canInvite {
                    Button { showInvite = true } label: { Label(L("federation.section.invite"), systemImage: "plus.circle") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(theme.primary)
                }
            }
            if appState.remoteVaultsStore.selectedVaultIsMirror {
                Text(L("federation.section.is_mirror"))
                    .font(.callout)
                    .foregroundStyle(theme.textDim)
            }
            if loading {
                ProgressView().controlSize(.small)
            } else if let error {
                Text(error).font(.callout).foregroundStyle(theme.toneText("danger"))
            } else if links.isEmpty {
                Text(L("federation.section.none"))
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
            self.error = L("federation.section.load_failed", appState.describe(error))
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
                    .foregroundStyle(l.status == "active" && !l.paused ? theme.toneText("info") : theme.toneText("warning"))
            }
            Text(l.peerURL).font(.caption.monospaced()).foregroundStyle(theme.textDim).textSelection(.enabled)
            let facts = [FederationCopy.lag(l), FederationCopy.pendingDeletes(l), FederationCopy.integrity(l),
                         l.lastContactAt.map { L("federation.last_contact", FederationCopy.relative($0)) },
                         l.publish.flatMap { $0.allowed ? ($0.index ? L("federation.publishes_indexed", $0.scopeLabel) : L("federation.publishes", $0.scopeLabel)) : nil }]
                .compactMap { $0 }
            if !facts.isEmpty {
                Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(theme.textDim)
            }
            if let warn = FederationCopy.erasureWarning(l) {
                Label(warn, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(theme.toneText("warning"))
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
            case .flagged: return L("federation.invite.scope.flagged")
            case .all: return L("federation.invite.scope.all")
            case .folder: return L("federation.invite.scope.folder")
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
            Text(L("federation.invite.title")).font(.headline)
            Text(L("federation.invite.detail"))
                .font(.callout).foregroundStyle(theme.textDim)
            TextField(L("federation.invite.server"), text: $serverHint)
                .textFieldStyle(.roundedBorder)
            Toggle(L("federation.invite.publish"), isOn: $publish)
                .disabled(!canPublish)
            if !canPublish {
                Text(L("federation.invite.publish_needs")).font(.caption).foregroundStyle(theme.textDim)
            }
            if publish, let policy {
                Picker(L("federation.invite.what"), selection: $scope) {
                    ForEach(ScopeChoice.allCases) { Text($0.label).tag($0) }
                }
                if scope == .folder {
                    TextField(L("federation.invite.folder"), text: $folder).textFieldStyle(.roundedBorder)
                }
                Toggle(L("federation.invite.index"), isOn: $index)
                Text(FederationCopy.publishConsent(policy))
                    .font(.callout)
                    .foregroundStyle(theme.text)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.warning.opacity(0.10)))
                Toggle(L("federation.invite.consent"), isOn: $consent)
            }
            if let error { Text(error).font(.callout).foregroundStyle(theme.toneText("danger")) }
            if let created {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("federation.invite.created"))
                        .font(.callout)
                    HStack {
                        Text(created.token).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
                        Spacer()
                        Button(L("books.common.copy")) { copy(created.token) }
                    }
                }
            }
            HStack {
                Spacer()
                Button(created == nil ? L("books.common.cancel") : L("books.common.close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if created == nil {
                    Button(submitting ? L("federation.invite.creating") : L("books.invite.submit")) { Task { await submit() } }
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
                error = detail ?? L("federation.invite.invalid")
            } else if case .server(403, _, _) = e {
                error = L("federation.invite.forbidden")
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
