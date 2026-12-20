import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// TAAK VOOR WORKER: implementeer DAVNode.parse en MultiStatus.parse. Signaturen niet wijzigen.

/// Minimaal XML-element met namespace. Gebruik Foundation's XMLParser met
/// `shouldProcessNamespaces = true`, zodat `namespace` de namespace-URI is en `name` de
/// lokale naam (zonder prefix).
public struct DAVNode: Sendable, Equatable {
    public var namespace: String
    public var name: String
    public var attributes: [String: String]
    /// Samengevoegde tekstinhoud (inclusief CDATA) van dít element, niet van kinderen,
    /// begin- en eindwitruimte weggehaald.
    public var text: String
    public var children: [DAVNode]

    public init(namespace: String, name: String, attributes: [String: String] = [:], text: String = "", children: [DAVNode] = []) {
        self.namespace = namespace
        self.name = name
        self.attributes = attributes
        self.text = text
        self.children = children
    }

    /// Eerste kind met deze namespace en naam.
    public func child(_ ns: String, _ name: String) -> DAVNode? {
        children.first { $0.namespace == ns && $0.name == name }
    }

    /// Alle kinderen met deze namespace en naam.
    public func children(_ ns: String, _ name: String) -> [DAVNode] {
        children.filter { $0.namespace == ns && $0.name == name }
    }

    /// Parset een document; geeft het root-element of nil bij ongeldige XML.
    public static func parse(_ data: Data) -> DAVNode? {
        final class OpenNode {
            var node: DAVNode
            var text = ""
            init(_ node: DAVNode) { self.node = node }
        }
        final class Delegate: NSObject, XMLParserDelegate {
            var stack: [OpenNode] = []
            var root: DAVNode?

            func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
                stack.append(OpenNode(DAVNode(namespace: namespaceURI ?? "", name: elementName, attributes: attributeDict)))
            }

            func parser(_ parser: XMLParser, foundCharacters string: String) {
                stack.last?.text += string
            }

            func parser(_ parser: XMLParser, foundCDATA CDATA: Data) {
                if let s = String(data: CDATA, encoding: .utf8) {
                    stack.last?.text += s
                }
            }

            func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
                guard let open = stack.popLast() else { return }
                var node = open.node
                node.text = open.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let parent = stack.last {
                    parent.node.children.append(node)
                } else {
                    root = node
                }
            }
        }

        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        guard parser.parse(), let root = delegate.root else { return nil }
        return root
    }
}

public enum DAVNamespace {
    public static let dav = "DAV:"
    public static let caldav = "urn:ietf:params:xml:ns:caldav"
    public static let apple = "http://apple.com/ns/ical/"
    public static let calendarServer = "http://calendarserver.org/ns/"
}

/// Eén <d:response> uit een 207 Multi-Status.
public struct DAVResponse: Sendable, Equatable {
    /// Inhoud van <d:href>, percent-gedecodeerd (bv. "/remote.php/dav/calendars/thijs/werk agenda/").
    public var href: String
    /// Statuscode uit <d:status> direct onder <d:response> (bij verwijderde items in sync-collection), anders nil.
    public var status: Int?
    /// Alle prop-elementen (de kinderen van <d:prop>) uit propstats met status 2xx, samengevoegd.
    public var properties: [DAVNode]
    /// Namen (namespace, lokale naam) van props uit propstats met een niet-2xx-status (bv. 404).
    public var missing: [String]

    public func prop(_ ns: String, _ name: String) -> DAVNode? {
        properties.first { $0.namespace == ns && $0.name == name }
    }
}

public enum MultiStatus {
    /// Parset een multistatus-document. Statusregels zien eruit als "HTTP/1.1 200 OK";
    /// neem het getal na de eerste spatie. `missing` bevat strings in de vorm "namespace|naam".
    /// Geeft lege array als het root-element geen DAV:multistatus is.
    public static func parse(_ data: Data) -> [DAVResponse] {
        guard let root = DAVNode.parse(data), root.namespace == DAVNamespace.dav, root.name == "multistatus" else { return [] }
        var responses: [DAVResponse] = []
        for responseNode in root.children(DAVNamespace.dav, "response") {
            var response = DAVResponse(href: "", status: nil, properties: [], missing: [])
            if let href = responseNode.child(DAVNamespace.dav, "href") {
                response.href = href.text.removingPercentEncoding ?? href.text
            }
            for propstat in responseNode.children(DAVNamespace.dav, "propstat") {
                let statusCode = propstat.child(DAVNamespace.dav, "status").flatMap { MultiStatus.statusCode($0.text) }
                guard let prop = propstat.child(DAVNamespace.dav, "prop") else { continue }
                if let statusCode, (200..<300).contains(statusCode) {
                    response.properties.append(contentsOf: prop.children)
                } else {
                    for child in prop.children {
                        response.missing.append("\(child.namespace)|\(child.name)")
                    }
                }
            }
            if let direct = responseNode.child(DAVNamespace.dav, "status") {
                response.status = MultiStatus.statusCode(direct.text)
            }
            responses.append(response)
        }
        return responses
    }

    /// "HTTP/1.1 200 OK" -> 200; het getal na de eerste spatie.
    private static func statusCode(_ statusText: String) -> Int? {
        guard let firstSpace = statusText.firstIndex(of: " ") else { return nil }
        let codePart = statusText[statusText.index(after: firstSpace)...]
        let digits = codePart.prefix { $0.isNumber }
        return Int(digits)
    }

    /// De sync-token uit een sync-collection REPORT (<d:sync-token> direct onder multistatus), of nil.
    public static func syncToken(_ data: Data) -> String? {
        guard let root = DAVNode.parse(data), root.namespace == DAVNamespace.dav, root.name == "multistatus" else { return nil }
        return root.child(DAVNamespace.dav, "sync-token")?.text
    }
}
