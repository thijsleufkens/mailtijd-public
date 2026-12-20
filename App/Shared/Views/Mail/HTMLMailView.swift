import SwiftUI
import WebKit
import MailtijdKit

/// HTML-mail veilig tonen: geen JavaScript, geen externe inhoud tenzij je dat toestaat
/// (trackingpixels!), links openen in de browser. Inline-afbeeldingen (cid:) worden data-URI's.
struct HTMLMailView {
    let html: String
    let inlineParts: [MailAttachment]
    let allowRemote: Bool
    @Binding var contentHeight: CGFloat
    #if os(macOS)
    /// Zoeken in dit bericht (⌘F); krijgt de webweergave zodra die bestaat.
    var find: MessageFind? = nil
    #endif

    static let blockRules = """
    [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]
    """

    func prepared() -> String {
        var body = html
        for part in inlineParts {
            guard let cid = part.contentID else { continue }
            let uri = "data:\(part.mimeType);base64,\(Data(part.data).base64EncodedString())"
            body = body.replacingOccurrences(of: "cid:\(cid)", with: uri, options: .caseInsensitive)
        }
        // Eigen kop: past mail in de breedte, nette typografie voor kale HTML.
        let style = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          html { -webkit-text-size-adjust: 100%; }
          body { font: -apple-system-body; margin: 0; padding: 12px 16px; word-wrap: break-word; color: #1d1d1f; background: #ffffff; }
          img { max-width: 100%; height: auto; }
          table { max-width: 100% !important; }
          pre { white-space: pre-wrap; }
          blockquote { border-left: 3px solid #d2d2d7; margin-left: 0; padding-left: 12px; color: #6e6e73; }
          mark.mt-find { background: #fde68a !important; color: inherit !important; border-radius: 2px; }
          mark.mt-find.mt-cur { background: #f59e0b !important; color: #000 !important; }
        </style>
        """
        if let head = body.range(of: "<head>", options: .caseInsensitive) {
            body.insert(contentsOf: style, at: head.upperBound)
        } else {
            body = style + body
        }
        return body
    }

    func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        return config
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: HTMLMailView
        var loadedSignature: String?

        init(_ parent: HTMLMailView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                #if os(iOS)
                _ = await UIApplication.shared.open(url)
                #else
                NSWorkspace.shared.open(url)
                #endif
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Nog een paar keer meten: afbeeldingen en lettertypen kunnen later de hoogte veranderen.
            for delay in [0.0, 0.4, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.measure(webView)
                }
            }
        }

        /// Hoogte meten met een korte JS-evaluatie vanuit de app (pagina-JS staat uit).
        private func measure(_ webView: WKWebView) {
            webView.evaluateJavaScript("document.documentElement.scrollHeight") { [weak self] result, _ in
                let h: CGFloat
                if let n = result as? NSNumber { h = CGFloat(truncating: n) } else { return }
                guard h > 0 else { return }
                Task { @MainActor in
                    guard let self, abs(self.parent.contentHeight - h) > 1 else { return }
                    self.parent.contentHeight = h
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func load(into webView: WKWebView, coordinator: Coordinator) {
        let signature = "\(html.hashValue)-\(allowRemote)"
        guard coordinator.loadedSignature != signature else { return }
        coordinator.loadedSignature = signature
        let page = prepared()
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if allowRemote {
            webView.loadHTMLString(page, baseURL: nil)
        } else {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "mailtijd-blokkeer-extern", encodedContentRuleList: Self.blockRules) { list, _ in
                if let list { controller.add(list) }
                webView.loadHTMLString(page, baseURL: nil)
            }
        }
    }
}

#if os(iOS)
extension HTMLMailView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: makeConfiguration())
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        web.isOpaque = false
        web.backgroundColor = .clear
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        load(into: web, coordinator: context.coordinator)
    }
}
#else
/// De webview krijgt de volle hoogte van de mail en staat zelf in een ScrollView.
/// Op de Mac slikt WKWebView scrollbewegingen in, ook als er niets te scrollen is;
/// stuur ze door zodat de lezer als geheel scrolt.
final class PassthroughWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

extension HTMLMailView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let web = PassthroughWebView(frame: .zero, configuration: makeConfiguration())
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        find?.webView = web
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if find?.webView !== web { find?.webView = web }
        load(into: web, coordinator: context.coordinator)
    }
}
#endif

/// Telt externe afbeeldingen, voor de "Afbeeldingen laden"-knop.
enum RemoteContent {
    static func count(in html: String) -> Int {
        let pattern = "(src|background)\\s*=\\s*[\"']?https?://"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
        return re.numberOfMatches(in: html, range: NSRange(html.startIndex..., in: html))
    }
}
