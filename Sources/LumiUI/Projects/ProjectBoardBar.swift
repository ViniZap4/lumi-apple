import SwiftUI
import LumiKit

/// The thin bar over a project board: project › board, "abrir projeto" (g p).
public struct ProjectBoardBar: View {
    let project: String
    let board: String
    let onOpen: () -> Void

    public init(project: String, board: String, onOpen: @escaping () -> Void) {
        self.project = project
        self.board = board
        self.onOpen = onOpen
    }
    @Environment(\.theme) private var theme

    public var body: some View {
        let ramp = theme.ramp
        HStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 10, weight: .medium)).foregroundStyle(theme.accent)
            Text(ProjectPaths.dir(of: project).isEmpty ? "Projeto" : (ProjectPaths.dir(of: project) as NSString).lastPathComponent)
                .font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(ramp.ink3)
            Text(((board as NSString).lastPathComponent as NSString).deletingPathExtension == "backlog" ? "Backlog" : ((board as NSString).lastPathComponent as NSString).deletingPathExtension)
                .font(.system(size: LumiType.xs)).foregroundStyle(ramp.ink2)
            Text("· cada cartão é uma issue").font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink3)
            Spacer()
            Button(action: onOpen) {
                HStack(spacing: 4) {
                    Text("abrir projeto")
                    Text("g p").font(.system(size: LumiType.xxs, design: .monospaced)).foregroundStyle(ramp.ink3)
                }
                .font(.system(size: LumiType.xxs, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(theme.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ramp.hairlineSoft).frame(height: 1) }
    }
}
