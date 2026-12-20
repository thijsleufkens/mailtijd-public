#if os(macOS)
import SwiftUI
import WebKit

/// Zoeken binnen het geopende bericht (⌘F, ⌘G, ⇧⌘G).
///
/// HTML-mail: de app markeert treffers met JavaScript dat zij zelf uitvoert (de mail zelf
/// mag geen JavaScript draaien) en scrollt de lezer naar de huidige treffer.
/// Platte tekst: `PlainTextBody` kleurt de treffers en de lezer scrollt naar de alinea.
@Observable
final class MessageFind {
    var isVisible = false
    var query = ""
    private(set) var count = 0
    private(set) var current = 0
    /// Verhoogt bij elke keer dat ⌘F de balk (opnieuw) moet focussen.
    private(set) var focusRequest = 0

    /// Gezet door `HTMLMailView` zodra de webweergave bestaat.
    @ObservationIgnored weak var webView: WKWebView?
    /// Platte tekst van het bericht, als er geen HTML is.
    @ObservationIgnored var plainText: String?
    /// Voor platte tekst: de lezer scrollt naar deze alinea.
    private(set) var plainParagraph: Int?

    func show() {
        isVisible = true
        focusRequest += 1
    }

    func close() {
        isVisible = false
        query = ""
        Task { await search() }
    }

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard count > 0 else { return }
        current = (current + delta + count) % count
        Task { await reveal() }
    }

    /// Opnieuw zoeken na een wijziging in de zoektekst (of een ander bericht).
    @MainActor
    func search() async {
        current = 0
        if let web = webView {
            let n = try? await web.evaluateJavaScript(Self.markJS(query))
            count = (n as? NSNumber)?.intValue ?? 0
        } else if let text = plainText {
            count = query.isEmpty ? 0 : Self.ranges(of: query, in: text).count
        } else {
            count = 0
        }
        await reveal()
    }

    @MainActor
    private func reveal() async {
        guard count > 0 else { plainParagraph = nil; return }
        if let web = webView {
            guard let top = (try? await web.evaluateJavaScript(Self.selectJS(current))) as? NSNumber,
                  top.doubleValue >= 0 else { return }
            // De webweergave is zo hoog als de mail; de ScrollView eromheen scrolt.
            let y = CGFloat(top.doubleValue)
            web.scrollToVisible(NSRect(x: 0, y: max(0, y - 120), width: 1, height: 240))
        } else if let text = plainText {
            let r = Self.ranges(of: query, in: text)
            guard current < r.count else { return }
            plainParagraph = Self.paragraphs(text).firstIndex { $0.range.contains(r[current].lowerBound) }
        }
    }

    // MARK: - Platte tekst

    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            out.append(r)
            from = r.upperBound
        }
        return out
    }

    /// Alinea's (gescheiden door een lege regel) met hun bereik in de tekst.
    static func paragraphs(_ text: String) -> [(text: String, range: Range<String.Index>)] {
        var out: [(String, Range<String.Index>)] = []
        var start = text.startIndex
        while start < text.endIndex {
            let end = text.range(of: "\n\n", range: start..<text.endIndex)?.upperBound ?? text.endIndex
            out.append((String(text[start..<end]), start..<end))
            start = end
        }
        return out
    }

    // MARK: - JavaScript (uitgevoerd door de app, niet door de mail)

    static func markJS(_ query: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [query], options: [])) ?? Data("[\"\"]".utf8)
        let arg = String(decoding: data, as: UTF8.self)
        return """
        (function(q){
          document.querySelectorAll('mark.mt-find').forEach(function(m){
            var p = m.parentNode; p.replaceChild(document.createTextNode(m.textContent), m); p.normalize();
          });
          if (!q || !document.body) return 0;
          var lq = q.toLowerCase();
          var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
          var nodes = [];
          while (w.nextNode()) {
            var n = w.currentNode, tag = n.parentNode && n.parentNode.nodeName;
            if (tag !== 'SCRIPT' && tag !== 'STYLE' && tag !== 'TITLE') nodes.push(n);
          }
          var count = 0;
          nodes.forEach(function(n){
            var t = n.nodeValue, lt = t.toLowerCase(), i = lt.indexOf(lq);
            if (i < 0) return;
            var f = document.createDocumentFragment(), last = 0;
            while (i >= 0) {
              f.appendChild(document.createTextNode(t.slice(last, i)));
              var m = document.createElement('mark'); m.className = 'mt-find';
              m.textContent = t.slice(i, i + q.length); f.appendChild(m);
              count++; last = i + q.length; i = lt.indexOf(lq, last);
            }
            f.appendChild(document.createTextNode(t.slice(last)));
            n.parentNode.replaceChild(f, n);
          });
          return count;
        })(\(arg)[0])
        """
    }

    static func selectJS(_ index: Int) -> String {
        """
        (function(k){
          var ms = document.querySelectorAll('mark.mt-find');
          ms.forEach(function(m){ m.classList.remove('mt-cur'); });
          var m = ms[k]; if (!m) return -1;
          m.classList.add('mt-cur');
          return m.getBoundingClientRect().top + window.scrollY;
        })(\(index))
        """
    }
}

/// De zoekbalk boven het bericht.
struct MessageFindBar: View {
    @Bindable var find: MessageFind
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Zoek in bericht", text: $find.query)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit { find.next() }
                .onKeyPress(.escape) { find.close(); return .handled }
            if !find.query.isEmpty {
                Text(find.count == 0 ? "Niet gevonden" : "\(find.current + 1) van \(find.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(find.count == 0 ? .red : .secondary)
                    .fixedSize()
            }
            Button { find.previous() } label: { Image(systemName: "chevron.up") }
                .disabled(find.count < 2)
                .help("Vorige (⇧⌘G)")
            Button { find.next() } label: { Image(systemName: "chevron.down") }
                .disabled(find.count < 2)
                .help("Volgende (⌘G of Return)")
            Button("Klaar") { find.close() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .task(id: find.focusRequest) { fieldFocused = true }
        .task(id: find.query) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await find.search()
        }
    }
}

/// ⌘F en ⌘G in het menu werken op het bericht dat nu open is.
struct MessageFindKey: FocusedValueKey {
    typealias Value = MessageFind
}

extension FocusedValues {
    var messageFind: MessageFind? {
        get { self[MessageFindKey.self] }
        set { self[MessageFindKey.self] = newValue }
    }
}
#endif
