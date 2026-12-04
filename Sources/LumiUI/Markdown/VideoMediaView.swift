import LumiKit
import SwiftUI
import AVKit

struct VideoMediaView: View {
    let url: URL
    /// The source fixes the height (`![[aula.mp4|640x360]]`): fill the box
    /// instead of keeping 16:9.
    var fixedHeight = false

    @State private var player: AVPlayer?
    @Environment(\.theme) private var theme
    @Environment(\.markdownLite) private var lite

    var body: some View {
        if lite {
            // Preview fallback — no AVPlayer instantiation. Loading a
            // ~50 MB video file off disk per cursor flip wrecks the
            // navigation feel; the user can open the note to watch.
            HStack(spacing: 6) {
                Image(systemName: "film")
                    .font(.caption)
                    .foregroundStyle(theme.accent)
                Text(L("canvas.media.video") + " · \(url.lastPathComponent)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .background(theme.overlayBackground.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Group {
                if fixedHeight {
                    VideoPlayer(player: player)
                } else {
                    VideoPlayer(player: player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                }
            }
            .onAppear {
                if player == nil { player = AVPlayer(url: url) }
            }
            .onDisappear {
                player?.pause()
            }
        }
    }
}

/// Audio embed (`![[aula.mp3]]`): a compact inline transport bar.
struct AudioMediaView: View {
    let url: URL

    @State private var player: AVPlayer?
    @Environment(\.theme) private var theme
    @Environment(\.markdownLite) private var lite

    static let barHeight: CGFloat = 54

    var body: some View {
        if lite {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(theme.accent)
                Text(L("canvas.media.audio") + " · \(url.lastPathComponent)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .background(theme.overlayBackground.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            AudioPlayerRepresentable(player: player)
                .frame(height: Self.barHeight)
                .onAppear {
                    if player == nil { player = AVPlayer(url: url) }
                }
                .onDisappear {
                    player?.pause()
                }
        }
    }
}

#if canImport(AppKit)
private struct AudioPlayerRepresentable: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}
#else
private struct AudioPlayerRepresentable: View {
    let player: AVPlayer?
    var body: some View { VideoPlayer(player: player) }
}
#endif
