import SwiftUI
import LumiKit

/// Preferences → IA, the Mac's own AI: on/off, provider (Apple / Ollama /
/// Chave própria), its availability in plain pt-BR, the optional helpers
/// (one switch each, all off by default) and what leaves the Mac.
/// Consents and agent tokens stay in the section below it.
public struct AIInAppSettingsView: View {
    @Binding public var settings: AIInAppSettings
    public let availability: [AIProviderKind: AIAvailability]
    /// False when this Mac can never run the Apple model (framework
    /// missing, Intel): the picker hides Apple.
    public let appleOffered: Bool
    public let anthropicKeyMasked: String?
    public let onSaveKey: (String) -> String?
    public let onClearKey: () -> Void
    public let onRefresh: () -> Void

    @State private var keyDraft = ""
    @State private var keyProblem: String?
    @Environment(\.theme) private var theme

    public init(settings: Binding<AIInAppSettings>, availability: [AIProviderKind: AIAvailability], appleOffered: Bool,
                anthropicKeyMasked: String?, onSaveKey: @escaping (String) -> String?, onClearKey: @escaping () -> Void,
                onRefresh: @escaping () -> Void) {
        self._settings = settings
        self.availability = availability
        self.appleOffered = appleOffered
        self.anthropicKeyMasked = anthropicKeyMasked
        self.onSaveKey = onSaveKey
        self.onClearKey = onClearKey
        self.onRefresh = onRefresh
    }

    var providers: [AIProviderKind] { AIProviderKind.allCases.filter { $0 != .apple || appleOffered } }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $settings.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Usar IA no lumi").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.text)
                    Text("ga no trecho selecionado, conversa da nota (gA) e os ajudantes abaixo. Desligada, nada de IA aparece no app.")
                        .font(.system(size: 12)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)

            if settings.enabled {
                providerSection
                Hairline()
                helpersSection
                Hairline()
                privacySection
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var providerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Provedor").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
            Picker("Provedor", selection: $settings.provider) {
                ForEach(providers) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            status(settings.provider)
            Text(settings.provider.dataNote).font(.system(size: 12)).foregroundStyle(theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            switch settings.provider {
            case .apple:
                EmptyView()
            case .ollama:
                HStack(spacing: 8) {
                    TextField("http://127.0.0.1:11434", text: $settings.ollamaURL).textFieldStyle(.roundedBorder).frame(width: 220)
                    TextField("modelo", text: $settings.ollamaModel).textFieldStyle(.roundedBorder).frame(width: 140)
                    Button("Verificar", action: onRefresh)
                }
                if AIInAppSettings.ollamaBase(settings.ollamaURL) == nil {
                    Text("Só endereços deste Mac (localhost / 127.0.0.1).").font(.system(size: 12)).foregroundStyle(theme.warning)
                }
            case .anthropic:
                keyRow
                Text("Modelos: \(AIAnthropicModels.agentic) na conversa, \(AIAnthropicModels.quick) em títulos, tags e resumos. O uso é cobrado na sua conta da Anthropic.")
                    .font(.system(size: 11.5)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func status(_ p: AIProviderKind) -> some View {
        let a = availability[p]
        HStack(spacing: 7) {
            Circle().fill(a == .available ? theme.primary : (a == nil ? theme.textDim : theme.warning)).frame(width: 8, height: 8)
            Text(a == nil ? "Verificando…" : (a == .available ? "Disponível" : (a?.reasonPT ?? "")))
                .font(.system(size: 12.5)).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var keyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let masked = anthropicKeyMasked {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill").foregroundStyle(theme.textDim)
                    Text(masked).font(ShellFont.chrome).foregroundStyle(theme.text)
                    Text("no Porta-chaves").font(.system(size: 12)).foregroundStyle(theme.textDim)
                    Button("Remover", role: .destructive, action: onClearKey)
                }
            } else {
                HStack(spacing: 8) {
                    SecureField("sk-ant-…", text: $keyDraft).textFieldStyle(.roundedBorder).frame(width: 300)
                    Button("Gravar") {
                        keyProblem = onSaveKey(keyDraft)
                        if keyProblem == nil { keyDraft = "" }
                    }
                    .disabled(keyDraft.isEmpty)
                }
                if let keyProblem { Text(keyProblem).font(.system(size: 12)).foregroundStyle(theme.warning) }
            }
        }
    }

    private var helpersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ajudantes (opcionais)").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
            helper(.titleTags, $settings.helperTitleTags)
            helper(.cardSummary, $settings.helperCardSummary)
            helper(.cardsFromText, $settings.helperCardsFromText)
            helper(.sprintSummary, $settings.helperSprintSummary)
        }
    }

    private func helper(_ k: AIHelpers.Kind, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 1) {
                Text(k.label).font(.system(size: 13)).foregroundStyle(theme.text)
                Text(k.explanation).font(.system(size: 11.5)).foregroundStyle(theme.textDim)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("O que sai do Mac").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.textDim)
            bullet("Apple e Ollama: nada. O modelo roda neste Mac.")
            bullet("Chave própria: só o trecho que você escolher, ou as notas que a IA ler na conversa, vão para a Anthropic.")
            bullet("Antes do primeiro uso em cada livro o lumi pede o seu consentimento (por provedor).")
            bullet("Livros compartilhados: a IA fica desligada até um administrador do livro ativar.")
            bullet("Livros selados: só a IA deste Mac.")
            bullet("Apagar sempre pede a sua aprovação, e toda alteração da IA pode ser desfeita.")
        }
    }

    private func bullet(_ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(theme.textDim)
            Text(t).font(.system(size: 12)).foregroundStyle(theme.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Usar IA neste livro?" (SPEC-AI §5), same copy as every client.
public struct AIConsentPrompt: View {
    public let provider: AIProviderKind
    public let bookName: String
    public let onAnswer: (AIConsentScope) -> Void
    @Environment(\.theme) private var theme

    public init(provider: AIProviderKind, bookName: String, onAnswer: @escaping (AIConsentScope) -> Void) {
        self.provider = provider
        self.bookName = bookName
        self.onAnswer = onAnswer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(theme.primary)
                Text(AIInAppGate.consentTitle()).font(.system(size: 15, weight: .semibold)).foregroundStyle(theme.text)
            }
            Text(bookName).font(ShellFont.chrome).foregroundStyle(theme.textDim)
            Text(AIInAppGate.consentBody(provider)).font(.system(size: 13)).foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Não") { onAnswer(.never) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Só desta vez") { onAnswer(.once) }
                Button("Sempre neste livro") { onAnswer(.always) }
            }
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .background(ElevatedSurface(radius: 14))
    }
}
