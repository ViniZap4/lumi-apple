import LumiKit
import SwiftUI
import AVKit

struct VideoMediaView: View {
    let url: URL
    /// The source fixes the height (`![[aula.mp4|640x360]]`): fill the box
    /// instead of keeping 16:9.
    var fixedHeight = false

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
            PlayedFile(url: url) { player in
                if fixedHeight {
                    VideoPlayer(player: player)
                } else {
                    VideoPlayer(player: player)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                }
            }
        }
    }
}

/// A file with its player, once it was looked at: a playlist under the name
/// of a video gets none.
private struct PlayedFile<Content: View>: View {
    let url: URL
    @ViewBuilder var content: (AVPlayer?) -> Content

    @State private var player: AVPlayer?
    @State private var refused = false
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if refused {
                Text(L("markdown.media.not_played", url.lastPathComponent))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.textDim)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.overlayBackground)
            } else {
                content(player)
            }
        }
        .task(id: url) {
            if (player?.currentItem?.asset as? AVURLAsset)?.url == url { return }
            player = nil
            let plays = await Task.detached(priority: .userInitiated) { [url] in RemoteMedia.isPlayable(url) }.value
            guard !Task.isCancelled else { return }
            refused = !plays
            if plays { player = AVPlayer(playerItem: .onDevice(url)) }
        }
        .onDisappear {
            player?.pause()
        }
    }
}

private extension AVPlayerItem {
    /// A media file can name others, by address too: none is opened.
    @MainActor static func onDevice(_ url: URL) -> AVPlayerItem {
        AVPlayerItem(asset: AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ]))
    }
}

/// Audio embed (`![[aula.mp3]]`): a compact inline transport bar.
struct AudioMediaView: View {
    let url: URL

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
            PlayedFile(url: url) { player in
                AudioPlayerRepresentable(player: player)
                    .frame(height: Self.barHeight)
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
