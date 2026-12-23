import SwiftUI
import WebKit
import LumiKit

#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Trivial WKWebView host that displays pre-rendered HTML/SVG content
/// — the output of `MathRenderService`. No `<script>` tags load here,
/// no KaTeX/Mermaid init: just `katex.min.css` (for the math glyph
/// styles) plus a theme-derived `<style>` block, and the rendered
/// payload inlined in `<body>`. Each spawn is essentially a CSS+font
/// load, which WebKit caches across sibling WebViews — so the second
/// block of a math-heavy note is cheap.
///
/// The display height is fixed up-front from `MathRenderService.Rendered.intrinsicHeight`;
/// no measurement round-trip needed. Scroll-wheel events forward to
/// the host scroll view (see `ScrollForwardingWKWebView`).
///
/// This view replaces the per-block KaTeX/Mermaid WebView which loaded
/// the full script bundle on every mount.
struct StaticContentWebView: View {
    /// Inline HTML or SVG. For math this is `katex.renderToString`'s
    /// output.
    let payload: String
    /// Wraps the payload with extra CSS — paragraph/heading math want
    /// theme-coloured text + link styling, block math doesn't.
    let role: Role
    /// Already-measured intrinsic height from the render service.
    let intrinsicHeight: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    enum Role {
        /// Block math: rendered output is the only content. No
        /// surrounding text styling needed.
        case mathBlock
        /// Paragraph math: rendered HTML includes a host `<p>` that
        /// already has font-size + line-height inline. We layer
        /// theme-derived `color` + link styling.
        case mathParagraph
        /// Heading math: same as paragraph but heading typography.
        case mathHeading
    }

    var body: some View {
        StaticContentRepresentable(
            html: makeHTML(),
            intrinsicHeight: intrinsicHeight,
            openLink: { openURL($0) }
        )
        .frame(height: intrinsicHeight)
    }

    private func makeHTML() -> String {
        let bg = "transparent"
        let textHex = theme.text.hexString ?? "#dddddd"
        let mutedHex = theme.textDim.hexString ?? "#888888"
        let primaryHex = theme.primary.hexString ?? "#88c0d0"

        let cssVars = """
          html, body { margin: 0; padding: 0; background: \(bg); color: \(textHex);
                       font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
                       -webkit-font-smoothing: antialiased; }
          a { color: \(primaryHex); text-decoration: underline;
              text-decoration-color: \(primaryHex); text-underline-offset: 2px; }
          a:hover { cursor: pointer; }
          code { background: rgba(127,127,127,0.16); padding: 1px 4px; border-radius: 4px;
                 font-family: ui-monospace, SF Mono, Menlo, monospace; font-size: 0.9em; }
          .img-alt { color: \(mutedHex); }
          .katex { font-size: 1.05em; }
          .katex-display { margin: 0; }
          svg { max-width: 100%; height: auto; }
          """

        let katexLink = "<link rel=\"stylesheet\" href=\"katex.min.css\">"

        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        \(katexLink)
        <style>\(cssVars)</style>
        </head>
        <body>\(payload)</body>
        </html>
        """
    }
}

// MARK: - No way out

/// The math web views show what this process wrote and nothing else: no
/// store that stays on disk, every connection into the dead proxy (as the
/// diagrams have), and a link never opens inside the web view.
@MainActor
enum MathWebView {
    private static let store = MermaidWorker.isolatedDataStore()

    static func configuration(script: Bool) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        cfg.defaultWebpagePreferences.allowsContentJavaScript = script
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        return cfg
    }

    /// Only the page that lumi wrote; the rest is cancelled.
    static func allows(_ url: URL?, isLink: Bool) -> Bool {
        guard !isLink, let url else { return false }
        return url.isFileURL || url.absoluteString == "about:blank"
    }
}

@MainActor
final class MathWebViewGuard: NSObject, WKNavigationDelegate {
    /// A link in a paragraph with math goes where every other link goes.
    var openLink: (URL) -> Void = { _ in }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isLink = action.navigationType == .linkActivated
        decisionHandler(MathWebView.allows(action.request.url, isLink: isLink) ? .allow : .cancel)
        if isLink, let url = action.request.url { openLink(Self.asWritten(url, shown: webView.url)) }
    }

    /// The web view resolves a relative link against the page's own file:
    /// back to what the note says.
    static func asWritten(_ url: URL, shown: URL? = nil, page: URL? = BundledWebAssets.writableWebDir) -> URL {
        guard url.isFileURL, let page else { return url }
        let dir = page.resolvingSymlinksInPath().path + "/", path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(dir), path.count > dir.count else { return url }
        var c = URLComponents()
        // `#heading` alone resolves to the page itself.
        c.path = path == shown?.resolvingSymlinksInPath().path ? "" : String(path.dropFirst(dir.count))
        c.fragment = url.fragment(percentEncoded: false)
        return c.url ?? url
    }
}

// MARK: - Platform representable

#if canImport(AppKit)
private struct StaticContentRepresentable: NSViewRepresentable {
    let html: String
    let intrinsicHeight: CGFloat
    let openLink: (URL) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let view = ScrollForwardingWKWebView(frame: .zero, configuration: MathWebView.configuration(script: false))
        context.coordinator.guardian.openLink = openLink
        view.navigationDelegate = context.coordinator.guardian
        // the system would fetch the page of a link to preview it
        view.allowsLinkPreview = false
        view.setValue(false, forKey: "drawsBackground")
        load(into: view)
        context.coordinator.lastHTML = html
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.guardian.openLink = openLink
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            load(into: nsView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var lastHTML: String = ""
        let guardian = MathWebViewGuard()
    }

    private func load(into view: WKWebView) {
        if let webDir = BundledWebAssets.writableWebDir,
           let renderFile = BundledWebAssets.writeRenderHTML(html) {
            view.loadFileURL(renderFile, allowingReadAccessTo: webDir)
        } else {
            view.loadHTMLString(html, baseURL: nil)
        }
    }
}
#endif

#if canImport(UIKit)
private struct StaticContentRepresentable: UIViewRepresentable {
    let html: String
    let intrinsicHeight: CGFloat
    let openLink: (URL) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let view = ScrollForwardingWKWebView(frame: .zero, configuration: MathWebView.configuration(script: false))
        context.coordinator.guardian.openLink = openLink
        view.navigationDelegate = context.coordinator.guardian
        // the system would fetch the page of a link to preview it
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        load(into: view)
        context.coordinator.lastHTML = html
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.guardian.openLink = openLink
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            load(into: uiView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var lastHTML: String = ""
        let guardian = MathWebViewGuard()
    }

    private func load(into view: WKWebView) {
        if let webDir = BundledWebAssets.writableWebDir,
           let renderFile = BundledWebAssets.writeRenderHTML(html) {
            view.loadFileURL(renderFile, allowingReadAccessTo: webDir)
        } else {
            view.loadHTMLString(html, baseURL: nil)
        }
    }
}
#endif

// MARK: - Color hex bridge (used by `makeHTML`)

private extension Color {
    var hexString: String? {
        #if canImport(AppKit)
        guard let ns = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let r = Int(round(ns.redComponent * 255))
        let g = Int(round(ns.greenComponent * 255))
        let b = Int(round(ns.blueComponent * 255))
        return String(format: "#%02x%02x%02x", r, g, b)
        #elseif canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02x%02x%02x",
                      Int(round(max(0, min(1, r)) * 255)),
                      Int(round(max(0, min(1, g)) * 255)),
                      Int(round(max(0, min(1, b)) * 255)))
        #else
        return nil
        #endif
    }
}
