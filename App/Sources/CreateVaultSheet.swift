import SwiftUI
import UniformTypeIdentifiers
import LumiKit
import LumiUI

/// "New book…" (SPEC-LIVROS §5): pick where it lives — a folder on this
/// device, or one of the signed-in accounts (`POST /api/vaults`, caller
/// becomes Admin). Name is required; slug is optional — when omitted the
/// server derives one from the name.
struct CreateVaultSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    /// nil = on this device.
    @State private var destination: AccountKey?
    @State private var showImporter = false
    let onAddFolder: (URL) -> Void

    @State private var name: String = ""
    @State private var slug: String = ""
    @State private var slugTouched: Bool = false
    @State private var errorMessage: String?
    @State private var isSubmitting: Bool = false

    /// When the user hasn't manually edited slug, mirror name → derived slug.
    /// Matches the server's own derivation rules: lowercase, non-alphanumerics
    /// replaced with `-`, trimmed.
    private var derivedSlug: String {
        let lowered = name.lowercased()
        let chars = lowered.map { c -> Character in
            c.isLetter || c.isNumber ? c : "-"
        }
        let collapsed = String(chars).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("books.create.title"))
                    .font(.headline)
                    .foregroundStyle(theme.text)
                Spacer()
                Button(L("books.common.cancel")) { dismiss() }
                    .buttonStyle(.borderless)
            }

            fieldLabel(L("books.create.where"))
            Picker(L("books.create.where"), selection: $destination) {
                Text(L("books.create.this_device")).tag(AccountKey?.none)
                ForEach(appState.accounts.accounts.filter { appState.accounts.state($0.key).isSignedIn }) { acc in
                    Text(acc.key.description).tag(Optional(acc.key))
                }
            }
            .labelsHidden()

            if destination == nil {
                Text(L("books.create.folder_hint"))
                    .font(.caption)
                    .foregroundStyle(theme.textDim)
                HStack {
                    Spacer()
                    Button(L("books.create.choose_folder")) { showImporter = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
            fieldLabel(L("books.create.name"))
            TextField(L("books.create.name_placeholder"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { _, _ in
                    if !slugTouched { slug = derivedSlug }
                }

            fieldLabel("Slug")
            TextField(L("books.create.slug_placeholder"), text: $slug)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS) || os(visionOS)
                .textInputAutocapitalization(.never)
                #endif
                .onChange(of: slug) { _, new in
                    slugTouched = !new.isEmpty && new != derivedSlug
                }

            Text(L("books.create.slug_hint"))
                .font(.caption)
                .foregroundStyle(theme.textDim)

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(theme.toneText("danger"))
                    .padding(.vertical, 4)
            }

            HStack {
                Spacer()
                Button {
                    Task { await submit() }
                } label: {
                    if isSubmitting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L("books.create.submit"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || isSubmitting)
            }
            }
        }
        .padding(24)
        .frame(minWidth: 380)
        .background(theme.background)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                onAddFolder(url)
                dismiss()
            }
        }
    }

    private func submit() async {
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        guard let key = destination, let client = appState.accounts.client(for: key) else { return }
        do {
            let vault = try await client.createVault(name: name, slug: slug.isEmpty ? nil : slug)
            // Register it as a bound book and open it straight away.
            if let book = appState.books.addBound(name: vault.name, account: key, vaultID: vault.id) {
                await appState.selectBook(book)
            }
            dismiss()
        } catch let error as LumiAPIError {
            errorMessage = describe(error)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func describe(_ error: LumiAPIError) -> String {
        error.localizedMessage { code, _ in
            code == "forbidden" ? L("books.create.forbidden") : nil
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(theme.textDim)
    }
}
