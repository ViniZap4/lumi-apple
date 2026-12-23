import SwiftUI
import WebKit

enum EmbedSource: Hashable, Sendable {
    case youtube(id: String)
    case vimeo(id: String)

    var iframeURL: URL? {
        switch self {
        case let .youtube(id):
            return URL(string: "https://www.youtube-nocookie.com/embed/\(id)")
        case let .vimeo(id):
            return URL(string: "https://player.vimeo.com/video/\(id)")
        }
    }
}

struct EmbedMediaView: View {
    let embed: EmbedSource
    /// The source fixes the height (`![|560x315](…)`): fill the box
    /// instead of keeping 16:9.
    var fixedHeight = false
    @Environment(\.theme) private var theme
    @Environment(\.markdownLite) private var lite

    var body: some View {
        if lite {
            // Preview-pane fallback — no WebView spawn. Just a label so
            // the reader can tell the slot contains a YouTube/Vimeo embed
            // without paying the iframe-load cost on every selection.
            HStack(spacing: 6) {
                Image(systemName: "play.rectangle")
                    .font(.caption)
                    .foregroundStyle(theme.accent)
                Text(embed.shortLabel)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(theme.textDim)
                Spacer()
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .background(theme.overlayBackground.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if embed.iframeURL != nil {
            if fixedHeight {
                EmbedWebViewRepresentable(embed: embed)
            } else {
                EmbedWebViewRepresentable(embed: embed)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
            }
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

extension EmbedSource {
    var shortLabel: String {
        switch self {
        case let .youtube(id): return "youtube · \(id)"
        case let .vimeo(id): return "vimeo · \(id)"
        }
    }
}

// MARK: - Player host (#17: YouTube "Error 153")
//
// YouTube refuses to play an embed whose request carries no Referer /
// client identity ("Video player configuration error — Error 153"). A
// bare `load(URLRequest(url: embed))` sends none. The player is instead
// an `<iframe>` inside a tiny local HTML page loaded with an https base
// URL, so the iframe request carries `Referer: https://lumi.app/` (the
// page sets `strict-origin-when-cross-origin`) and `origin=`.
//
// Locked down: no script message handlers, a non-persistent data store,
// a CSP that only frames the player hosts, and a navigation policy that
// keeps the main frame on the wrapper; anything the player opens
// ("Watch on YouTube", the logo, target=_blank) goes to the browser.

enum EmbedPlayerPage {
    /// Origin the wrapper page claims (the Referer the player sees).
    static let origin = "https://lumi.app"
    static var baseURL: URL { URL(string: origin + "/")! }

    /// Hosts the player may navigate its own frame to.
    static let playerHosts: Set<String> = [
        "www.youtube-nocookie.com", "youtube-nocookie.com", "www.youtube.com", "youtube.com",
        "player.vimeo.com", "vimeo.com", "accounts.google.com", "www.google.com", "googleads.g.doubleclick.net",
        "static.doubleclick.net", "i.ytimg.com", "s.ytimg.com", "jnn-pa.googleapis.com",
    ]

    /// The player URL with the parameters YouTube wants from embedders.
    static func playerURL(_ embed: EmbedSource) -> URL? {
        guard let url = embed.iframeURL, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if case .youtube = embed {
            comps.queryItems = [
                URLQueryItem(name: "origin", value: origin),
                URLQueryItem(name: "rel", value: "0"),
                URLQueryItem(name: "playsinline", value: "1"),
            ]
        }
        return comps.url
    }

    /// The wrapper document: one full-bleed iframe, no script.
    static func html(_ embed: EmbedSource) -> String? {
        guard let src = playerURL(embed)?.absoluteString else { return nil }
        let attr = src.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src https://www.youtube-nocookie.com https://player.vimeo.com; style-src 'unsafe-inline'">
        <style>html,body{margin:0;height:100%;background:transparent;overflow:hidden}iframe{border:0;width:100%;height:100%;display:block}</style>
        </head><body><iframe src="\(attr)" referrerpolicy="strict-origin-when-cross-origin" allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
    }

    enum Decision: Equatable { case allow, cancel, external(URL) }

    /// Navigation policy: the wrapper (about:blank / the base URL) and the
    /// player's own subframe loads stay; a main-frame move elsewhere or
    /// any non-player link opens in the browser (http/https only).
    static func decide(url: URL?, mainFrame: Bool, userClick: Bool) -> Decision {
        guard let url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" { return .allow }
        if mainFrame {
            if url.absoluteString == baseURL.absoluteString { return .allow }
            return scheme == "https" || scheme == "http" ? .external(url) : .cancel
        }
        guard scheme == "https", let host = url.host?.lowercased() else { return .cancel }
        if playerHosts.contains(host) { return userClick ? .external(url) : .allow }
        return userClick ? .external(url) : .cancel
    }
}

@MainActor
final class EmbedPlayerDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    var openExternal: (URL) -> Void = { url in
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let main = action.targetFrame?.isMainFrame ?? true
        switch EmbedPlayerPage.decide(url: action.request.url, mainFrame: main,
                                      userClick: action.navigationType == .linkActivated && main) {
        case .allow: decisionHandler(.allow)
        case .cancel: decisionHandler(.cancel)
        case let .external(url):
            decisionHandler(.cancel)
            openExternal(url)
        }
    }

    /// `target=_blank` (the YouTube logo, "Watch on YouTube").
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            openExternal(url)
        }
        return nil
    }
}

@MainActor
private func makeEmbedWebView(_ delegate: EmbedPlayerDelegate) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.mediaTypesRequiringUserActionForPlayback = .all
    #if canImport(UIKit)
    config.allowsInlineMediaPlayback = true
    #endif
    let view = ScrollForwardingWKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = delegate
    view.uiDelegate = delegate
    view.allowsLinkPreview = false
    return view
}

@MainActor
private func loadEmbed(_ view: WKWebView, _ embed: EmbedSource, _ loaded: inout EmbedSource?) {
    guard loaded != embed, let html = EmbedPlayerPage.html(embed) else { return }
    loaded = embed
    view.loadHTMLString(html, baseURL: EmbedPlayerPage.baseURL)
}

#if canImport(UIKit)
import UIKit

private struct EmbedWebViewRepresentable: UIViewRepresentable {
    let embed: EmbedSource

    @MainActor final class Coordinator { let delegate = EmbedPlayerDelegate(); var loaded: EmbedSource? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let view = makeEmbedWebView(context.coordinator.delegate)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        loadEmbed(uiView, embed, &context.coordinator.loaded)
    }
}
#elseif canImport(AppKit)
import AppKit

private struct EmbedWebViewRepresentable: NSViewRepresentable {
    let embed: EmbedSource

    @MainActor final class Coordinator { let delegate = EmbedPlayerDelegate(); var loaded: EmbedSource? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = makeEmbedWebView(context.coordinator.delegate)
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        loadEmbed(nsView, embed, &context.coordinator.loaded)
    }
}
#endif
