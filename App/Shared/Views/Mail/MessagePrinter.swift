import SwiftUI
import WebKit
import MailtijdKit

/// Drukt een bericht af: een kop (onderwerp, van, aan, cc, datum, bijlagen) boven de inhoud,
/// opgemaakt in een onzichtbare webweergave. Dezelfde regels als bij tonen: geen JavaScript,
/// externe afbeeldingen alleen als die voor dit bericht aan staan.
@MainActor
final class MessagePrinter: NSObject, WKNavigationDelegate {
    /// Houdt de lopende afdruk vast tot het printpaneel klaar is.
    private static var current: MessagePrinter?

    private let web: WKWebView
    private let jobName: String

    static func print(_ summary: MessageSummary, parsed: ParsedMessage, allowRemote: Bool) {
        let printer = MessagePrinter(summary: summary, parsed: parsed, allowRemote: allowRemote)
        current = printer
    }

    private init(summary: MessageSummary, parsed: ParsedMessage, allowRemote: Bool) {
        jobName = summary.subject.isEmpty ? "Bericht" : summary.subject
        let page = Self.page(summary: summary, parsed: parsed, allowRemote: allowRemote)
        let mailView = HTMLMailView(html: "", inlineParts: [], allowRemote: allowRemote, contentHeight: .constant(0))
        // Een A4-achtige breedte, zodat de opmaak niet op een smalle lezer is afgestemd.
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 680, height: 900), configuration: mailView.makeConfiguration())
        super.init()
        web.navigationDelegate = self
        let controller = web.configuration.userContentController
        if allowRemote {
            web.loadHTMLString(page, baseURL: nil)
        } else {
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "mailtijd-blokkeer-extern", encodedContentRuleList: HTMLMailView.blockRules) { [web] list, _ in
                if let list { controller.add(list) }
                web.loadHTMLString(page, baseURL: nil)
            }
        }
    }

    // MARK: - Pagina

    static func page(summary: MessageSummary, parsed: ParsedMessage, allowRemote: Bool) -> String {
        let e = HTMLCompose.escape
        func people(_ list: [EmailAddress]) -> String {
            list.map { a in a.name.map { "\(e($0)) &lt;\(e(a.address))&gt;" } ?? e(a.address) }.joined(separator: ", ")
        }
        var rows: [(String, String)] = [("Van", people(summary.from))]
        if !summary.to.isEmpty { rows.append(("Aan", people(summary.to))) }
        if !summary.cc.isEmpty { rows.append(("Cc", people(summary.cc))) }
        rows.append(("Datum", e(summary.date.formatted(date: .complete, time: .shortened))))
        let files = parsed.visibleAttachments
        if !files.isEmpty {
            rows.append(("Bijlagen", files.map { "\(e($0.filename)) (\(Fmt.size($0.data.count)))" }.joined(separator: ", ")))
        }
        let subject = summary.subject.isEmpty ? "(geen onderwerp)" : summary.subject
        let header = """
        <div class="mt-print-head">
          <h1>\(e(subject))</h1>
          <table>\(rows.map { "<tr><th>\($0.0)</th><td>\($0.1)</td></tr>" }.joined())</table>
        </div>
        """
        let style = """
        <style>
          .mt-print-head { font: 11pt -apple-system, "Helvetica Neue", sans-serif; color: #000; margin: 0 0 16px; padding-bottom: 10px; border-bottom: 1px solid #999; }
          .mt-print-head h1 { font-size: 15pt; font-weight: 600; margin: 0 0 8px; }
          .mt-print-head table { border-collapse: collapse; }
          .mt-print-head th { text-align: right; font-weight: 600; color: #555; padding: 1px 10px 1px 0; vertical-align: top; white-space: nowrap; }
          .mt-print-head td { padding: 1px 0; }
          .mt-print-plain { font: 11pt -apple-system, "Helvetica Neue", sans-serif; white-space: pre-wrap; word-wrap: break-word; }
          @media print { body { padding: 0 !important; } }
        </style>
        """

        guard let html = parsed.html else {
            let text = e(parsed.plainText ?? "")
            return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(style)</head><body>\(header)<div class=\"mt-print-plain\">\(text)</div></body></html>"
        }
        var body = HTMLMailView(html: html, inlineParts: parsed.attachments.filter(\.isInline), allowRemote: allowRemote, contentHeight: .constant(0)).prepared()
        // Kop direct na <body …>, stijl in de kop (prepared() heeft er al een <style> in gezet).
        if let open = body.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            body.insert(contentsOf: header, at: open.upperBound)
        } else {
            body = header + body
        }
        if let head = body.range(of: "</head>", options: .caseInsensitive) {
            body.insert(contentsOf: style, at: head.lowerBound)
        } else {
            body = style + body
        }
        return body
    }

    // MARK: - Afdrukken

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Even wachten: afbeeldingen (data-URI's) worden net na didFinish nog getekend.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            showPrintPanel()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Self.current = nil
    }

    #if os(macOS)
    private func showPrintPanel() {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        let op = web.printOperation(with: info)
        op.jobTitle = jobName
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        // Zonder frame tekent WKWebView lege pagina's.
        op.view?.frame = web.bounds
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            op.runModal(for: window, delegate: self, didRun: #selector(printDidRun(_:success:contextInfo:)), contextInfo: nil)
        } else {
            op.run()
            Self.current = nil
        }
    }

    @objc private func printDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        Self.current = nil
    }
    #else
    private func showPrintPanel() {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = jobName
        controller.printInfo = info
        controller.printFormatter = web.viewPrintFormatter()
        let done: UIPrintInteractionController.CompletionHandler = { _, _, _ in
            Self.current = nil
        }
        if UIDevice.current.userInterfaceIdiom == .pad,
           let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            let anchor = CGRect(x: window.bounds.maxX - 80, y: window.safeAreaInsets.top, width: 1, height: 1)
            controller.present(from: anchor, in: window, animated: true, completionHandler: done)
        } else {
            controller.present(animated: true, completionHandler: done)
        }
    }
    #endif
}
