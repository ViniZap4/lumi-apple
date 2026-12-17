import Foundation
import LumiKit
#if canImport(AppKit)
import AppKit
#endif

/// Approving a TUI/CLI sign-in from the Mac (LUMI-343, SPEC-ENTERPRISE
/// §11.7). The sheet only ever approves on the person's explicit Aprovar.
extension AppState {
    /// Signed-in accounts, in the shared order.
    var deviceApprovalAccounts: [AccountKey] {
        accounts.accounts.map(\.key).filter { accounts.state($0).isSignedIn }
    }

    /// Palette "Aprovar login de dispositivo": an empty code field.
    func openDeviceApproval(code: String? = nil, among keys: [AccountKey]? = nil) {
        let candidates = keys ?? deviceApprovalAccounts
        guard !candidates.isEmpty else {
            showToast(L("links.lumi.error", DeviceApprovalLink.Failure.noAccount.description), tone: .error)
            return
        }
        // A sheet already open keeps its state unless a link brings a code.
        if deviceApproval.map({ code == nil || $0.isBusy }) == true { return }
        deviceApproval?.close()
        let preferred = activeAccountKey.flatMap { candidates.contains($0) ? $0 : nil }
        let store = accounts
        let model = DeviceApprovalModel(
            accounts: candidates,
            account: candidates.count == 1 ? candidates[0] : preferred,
            code: code,
            service: { key in store.client(for: key).map { LumiDeviceApprovalService(client: $0) } }
        )
        deviceApproval = model
        // A prefilled code is looked up (read-only), never approved.
        if model.canVerify { Task { await model.verify() } }
    }

    /// `lumi://device?code=…[&server=…]`, strictly validated.
    func handleDeviceURL(_ url: URL) {
        do {
            let request = try DeviceApprovalLink.parse(url)
            let keys = try DeviceApprovalLink.candidates(request, signedIn: deviceApprovalAccounts)
            #if canImport(AppKit)
            NSApp.activate()
            #endif
            openDeviceApproval(code: request.code, among: keys)
        } catch {
            showToast(L("links.lumi.error", error.description), tone: .error)
        }
    }

    func closeDeviceApproval() {
        deviceApproval?.close()
        deviceApproval = nil
    }
}
