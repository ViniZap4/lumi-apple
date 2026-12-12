import SwiftUI
import LumiKit

/// "Propriedades da nota: Linha (padrão) / Lateral" (SPEC-QUADRO-VIVO
/// §11.1): where a whole note opens its properties grid, per device
/// (`issue_props` in `apple.yaml`). `l` / Enter cycle it in place (the
/// screen's extra row `x.issue-props`); `Space v p` opens / closes it.
public struct IssuePropsSettingsRow: View {
    @Binding var selection: IssuePropsPlacement

    public init(selection: Binding<IssuePropsPlacement>) {
        _selection = selection
    }

    public var body: some View {
        SettingsRowLayout {
            SettingsRowLabel(title: Text(L("settings.issue_props")), help: L("settings.issue_props.detail"), badge: nil)
        } control: {
            Picker("", selection: $selection) {
                ForEach(IssuePropsPlacement.allCases, id: \.self) { p in Text(p.label).tag(p) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .settingsCard()
    }
}
