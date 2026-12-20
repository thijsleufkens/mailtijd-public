import Foundation

/// Hulp voor opgemaakte mail: platte tekst naar HTML (met links) en plaatjes uit de
/// editor (data:-URI's) omzetten naar inline MIME-delen met een Content-ID.
public enum HTMLCompose {
    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Platte tekst als HTML: regels blijven regels, en links worden klikbaar:
    /// `[tekst](https://…)`, losse `https://…`, `www.…` en e-mailadressen.
    public static func fromPlain(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { linkify(String($0)) }
            .joined(separator: "<br>")
    }

    static func linkify(_ line: String) -> String {
        // Eerst Markdown-links eruit halen, dan de rest escapen en losse links omzetten.
        let md = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^\s)]+|mailto:[^\s)]+)\)"#)
        var out = ""
        var last = line.startIndex
        for m in md.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            let r = Range(m.range, in: line)!
            out += bareLinks(String(line[last..<r.lowerBound]))
            let label = String(line[Range(m.range(at: 1), in: line)!])
            let url = String(line[Range(m.range(at: 2), in: line)!])
            out += "<a href=\"\(escape(url))\">\(escape(label))</a>"
            last = r.upperBound
        }
        out += bareLinks(String(line[last...]))
        return out
    }

    static func bareLinks(_ s: String) -> String {
        let re = try! NSRegularExpression(pattern: #"(https?://[^\s<>"]+[^\s<>".,;:!?)])|(www\.[^\s<>"]+[^\s<>".,;:!?)])|([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})"#)
        var out = ""
        var last = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            let r = Range(m.range, in: s)!
            out += escape(String(s[last..<r.lowerBound]))
            let text = String(s[r])
            let href: String
            if m.range(at: 3).location != NSNotFound { href = "mailto:" + text }
            else if m.range(at: 2).location != NSNotFound { href = "https://" + text }
            else { href = text }
            out += "<a href=\"\(escape(href))\">\(escape(text))</a>"
            last = r.upperBound
        }
        return out + escape(String(s[last...]))
    }

    public struct InlineImage: Sendable, Equatable {
        public var contentID: String
        public var mimeType: String
        public var data: [UInt8]
    }

    /// Vervangt `src="data:image/…;base64,…"` door `src="cid:…"` en geeft de plaatjes terug.
    /// Gelijke plaatjes worden één deel.
    public static func extractInlineImages(_ html: String, domain: String) -> (html: String, images: [InlineImage]) {
        let re = try! NSRegularExpression(pattern: #"src\s*=\s*(["'])data:(image/[A-Za-z0-9.+-]+);base64,([A-Za-z0-9+/=\s]+)\1"#, options: .caseInsensitive)
        var images: [InlineImage] = []
        var byData: [String: String] = [:]
        var out = ""
        var last = html.startIndex
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let r = Range(m.range, in: html)!
            let mime = String(html[Range(m.range(at: 2), in: html)!]).lowercased()
            let b64 = String(html[Range(m.range(at: 3), in: html)!]).filter { !$0.isWhitespace }
            out += html[last..<r.lowerBound]
            let cid: String
            if let existing = byData[b64] {
                cid = existing
            } else if let data = Data(base64Encoded: b64) {
                cid = "img\(images.count + 1).\(UUID().uuidString.prefix(8).lowercased())@\(domain)"
                byData[b64] = cid
                images.append(InlineImage(contentID: cid, mimeType: mime, data: Array(data)))
            } else {
                out += html[r]
                last = r.upperBound
                continue
            }
            out += "src=\"cid:\(cid)\""
            last = r.upperBound
        }
        out += html[last...]
        return (out, images)
    }

    /// De inhoud van een ontvangen HTML-mail om te citeren of door te sturen: alleen wat
    /// binnen <body> staat, zonder scripts, stijlblokken, formulieren en on…-attributen.
    public static func bodyFragment(_ html: String) -> String {
        var s = html
        if let open = s.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            s = String(s[open.upperBound...])
            if let close = s.range(of: "</body>", options: [.caseInsensitive, .backwards]) { s = String(s[..<close.lowerBound]) }
        }
        for tag in ["script", "style", "head", "title", "iframe", "object", "embed", "form", "noscript"] {
            s = s.replacingOccurrences(of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", with: "", options: [.regularExpression, .caseInsensitive])
            s = s.replacingOccurrences(of: "<\(tag)\\b[^>]*/?>", with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<(meta|link|base)\\b[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "(href|src)\\s*=\\s*([\"']?)\\s*javascript:[^\"'>]*\\2", with: "$1=\"#\"", options: [.regularExpression, .caseInsensitive])
        return s
    }

    /// Geciteerd blok onder je antwoord.
    public static func quote(attribution: String, html: String) -> String {
        "<div>\(escape(attribution))</div><blockquote type=\"cite\">\(html)</blockquote>"
    }

    /// Volledig HTML-document voor verzending, met een rustige standaardopmaak.
    public static func document(body: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <style>
        body { font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 14px; line-height: 1.45; }
        table { border-collapse: collapse; }
        td, th { border: 1px solid #c8c8cc; padding: 4px 8px; }
        blockquote { border-left: 3px solid #d2d2d7; margin: 0 0 0 4px; padding-left: 10px; color: #555; }
        img { max-width: 100%; }
        </style></head>
        <body>\(body)</body></html>
        """
    }
}
