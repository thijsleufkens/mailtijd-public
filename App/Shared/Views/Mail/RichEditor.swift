import SwiftUI
import WebKit
import MailtijdKit

/// Bestuurt de opmaak-editor vanuit SwiftUI (knoppen) en houdt de actuele HTML bij.
@Observable
final class RichEditorController {
    /// De inhoud van de editor (alleen wat in <body> staat).
    var html: String = ""
    /// Opmaak die op de cursorplek aan staat: bold, italic, underline, strike, ul, ol, link.
    var active: Set<String> = []
    fileprivate weak var webView: WKWebView?

    func command(_ name: String, _ value: String? = nil) {
        let arg = value.map { ", false, \(Self.js($0))" } ?? ""
        run("document.execCommand(\(Self.js(name))\(arg)); window.__mt.changed();")
    }

    func insertHTML(_ html: String) {
        run("window.__mt.insertHTML(\(Self.js(html)));")
    }

    func insertImage(data: Data, mimeType: String) {
        let uri = "data:\(mimeType);base64,\(data.base64EncodedString())"
        insertHTML("<img src=\"\(uri)\" style=\"max-width:100%\">")
    }

    func insertTable(rows: Int, columns: Int) {
        let cell = "<td style=\"border:1px solid #c8c8cc;padding:4px 8px\">&nbsp;</td>"
        let row = "<tr>" + String(repeating: cell, count: columns) + "</tr>"
        insertHTML("<table style=\"border-collapse:collapse\">" + String(repeating: row, count: rows) + "</table><br>")
    }

    /// Link op de selectie; zonder selectie wordt de link zelf ingevoegd. De selectie is
    /// bewaard voordat het linkvenster de focus wegnam.
    func link(_ url: String) {
        run("window.__mt.link(\(Self.js(url)));")
    }

    func focus() { run("document.body.focus();") }

    private func run(_ js: String) {
        webView?.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
    }

    static func js(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }
}

/// Opmaak-editor: een bewerkbare webpagina. De pagina zelf mag geen scripts draaien en
/// niets van buiten laden (CSP); alleen ons eigen script draait, in een eigen JS-wereld.
struct RichEditor {
    let initialHTML: String
    let controller: RichEditorController

    static let editorScript = """
    (function () {
      const post = () => window.webkit.messageHandlers.editor.postMessage(document.body.innerHTML);
      let timer = null;
      const changed = () => { clearTimeout(timer); timer = setTimeout(post, 250); };
      const insertHTML = (h) => { document.body.focus(); document.execCommand('insertHTML', false, h); changed(); };
      const readImages = (files) => {
        let any = false;
        for (const f of files) {
          if (!f.type.startsWith('image/')) continue;
          any = true;
          const r = new FileReader();
          r.onload = () => insertHTML('<img src="' + r.result + '" style="max-width:100%">');
          r.readAsDataURL(f);
        }
        return any;
      };
      let saved = null;
      const save = () => {
        if (!document.hasFocus()) return;
        const s = getSelection();
        if (s.rangeCount) saved = s.getRangeAt(0).cloneRange();
      };
      const restore = () => {
        document.body.focus();
        if (!saved) return;
        const s = getSelection(); s.removeAllRanges(); s.addRange(saved);
      };
      const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;');
      const state = () => {
        const on = [];
        const q = (c) => { try { return document.queryCommandState(c); } catch (e) { return false; } };
        if (q('bold')) on.push('bold');
        if (q('italic')) on.push('italic');
        if (q('underline')) on.push('underline');
        if (q('strikeThrough')) on.push('strike');
        if (q('insertUnorderedList')) on.push('ul');
        if (q('insertOrderedList')) on.push('ol');
        const s = getSelection();
        let n = s.anchorNode;
        while (n && n !== document.body) { if (n.nodeName === 'A') { on.push('link'); break; } n = n.parentNode; }
        window.webkit.messageHandlers.state.postMessage(on);
      };
      const link = (url) => {
        restore();
        const s = getSelection();
        if (!s.rangeCount || s.isCollapsed) {
          document.execCommand('insertHTML', false, '<a href="' + esc(url) + '">' + esc(url) + '</a>&nbsp;');
        } else {
          document.execCommand('createLink', false, url);
        }
        changed(); state();
      };
      document.addEventListener('selectionchange', () => { save(); state(); });
      document.addEventListener('keyup', state);
      document.addEventListener('input', changed);
      document.addEventListener('paste', (e) => {
        const files = Array.from(e.clipboardData ? e.clipboardData.files : []);
        if (files.length && readImages(files)) { e.preventDefault(); }
        else { setTimeout(changed, 0); }
      });
      document.addEventListener('drop', (e) => {
        const files = Array.from(e.dataTransfer ? e.dataTransfer.files : []);
        if (files.length && readImages(files)) { e.preventDefault(); }
      });
      window.__mt = { changed: () => { changed(); state(); }, insertHTML, link };
      post();
    })();
    """

    func page() -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: cid:; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          :root { color-scheme: light dark; }
          html, body { margin: 0; min-height: 100%; }
          body { font: -apple-system-body; font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 14px; line-height: 1.45;
                 padding: 10px 14px; outline: none; word-wrap: break-word; min-height: 260px; }
          table { border-collapse: collapse; }
          td, th { border: 1px solid #c8c8cc; padding: 4px 8px; min-width: 2em; }
          blockquote { border-left: 3px solid #c8c8cc; margin: 0 0 0 4px; padding-left: 10px; color: #6e6e73; }
          img { max-width: 100%; height: auto; }
          a { color: #0a64d6; }
        </style></head>
        <body contenteditable="true">\(initialHTML)</body></html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let controller: RichEditorController
        init(controller: RichEditorController) { self.controller = controller }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "state" {
                controller.active = Set((message.body as? [String]) ?? [])
            } else if let html = message.body as? String {
                controller.html = html
            }
        }

        // Links in de editor openen niet; je bewerkt ze alleen.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            navigationAction.navigationType == .other ? .allow : .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeWebView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let ucc = config.userContentController
        ucc.add(context.coordinator, contentWorld: .defaultClient, name: "editor")
        ucc.add(context.coordinator, contentWorld: .defaultClient, name: "state")
        ucc.addUserScript(WKUserScript(source: Self.editorScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        controller.webView = web
        controller.html = initialHTML
        web.loadHTMLString(page(), baseURL: nil)
        return web
    }
}

#if os(iOS)
extension RichEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let web = makeWebView(context: context)
        web.isOpaque = false
        web.backgroundColor = .clear
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}
#else
extension RichEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let web = makeWebView(context: context)
        web.setValue(false, forKey: "drawsBackground")
        return web
    }
    func updateNSView(_ web: WKWebView, context: Context) {}
}
#endif

/// Knoppenbalk boven de editor.
struct RichEditorToolbar: View {
    let controller: RichEditorController
    var onInsertImage: () -> Void
    @State private var askingLink = false
    @State private var linkText = "https://"

    var body: some View {
        HStack(spacing: 2) {
            button("bold", "Vet", on: "bold") { controller.command("bold") }
            button("italic", "Cursief", on: "italic") { controller.command("italic") }
            button("underline", "Onderstreept", on: "underline") { controller.command("underline") }
            button("strikethrough", "Doorgehaald", on: "strike") { controller.command("strikeThrough") }
            Divider().frame(height: 16).padding(.horizontal, 4)
            button("list.bullet", "Opsomming", on: "ul") { controller.command("insertUnorderedList") }
            button("list.number", "Genummerde lijst", on: "ol") { controller.command("insertOrderedList") }
            Divider().frame(height: 16).padding(.horizontal, 4)
            button("link", "Link", on: "link") { askingLink = true }
            button("photo", "Afbeelding in de tekst") { onInsertImage() }
            Menu {
                ForEach([(2, 2), (3, 3), (4, 3), (5, 4)], id: \.0) { r, c in
                    Button("\(r) × \(c)") { controller.insertTable(rows: r, columns: c) }
                }
            } label: {
                Image(systemName: "tablecells")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Tabel invoegen")
            .accessibilityLabel("Tabel invoegen")
            Spacer()
            button("textformat.slash", "Opmaak wissen") { controller.command("removeFormat") }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
        .alert("Link toevoegen", isPresented: $askingLink) {
            TextField("https://", text: $linkText)
            Button("Voeg toe") {
                var url = linkText.trimmingCharacters(in: .whitespaces)
                if !url.contains(":") { url = "https://" + url }
                controller.link(url)
                linkText = "https://"
            }
            Button("Annuleer", role: .cancel) {}
        } message: {
            Text("Met tekst geselecteerd wordt die tekst de link; anders komt het adres zelf in de tekst.")
        }
    }

    private func button(_ icon: String, _ label: String, on key: String? = nil, action: @escaping () -> Void) -> some View {
        let isOn = key.map { controller.active.contains($0) } ?? false
        return Button(action: action) {
            Image(systemName: icon)
                .frame(width: 26, height: 22)
                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                .background(isOn ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
