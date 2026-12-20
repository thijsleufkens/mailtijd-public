import Foundation

public enum IMAPError: Error, Equatable, Sendable {
    case no(String)
    case bad(String)
    case bye(String)
    case unexpectedGreeting(String)
    case protocolError(String)
}

/// Eén ongetagde respons (`* ...`).
public enum IMAPUntagged: Equatable, Sendable {
    case condition(status: String, code: String?, text: String)   // OK/NO/BAD/BYE/PREAUTH
    case capability([String])
    case list(attributes: [String], delimiter: String?, name: String)
    case exists(Int)
    case recent(Int)
    case expunge(Int)
    case fetch(seq: Int, attributes: [String: IMAPValue])
    case search([Int])
    case status(mailbox: String, values: [String: Int])
    case flags([String])
    case other(String)
}

public struct IMAPResponse: Sendable {
    public var untagged: [IMAPUntagged]
    public var code: String?
    public var text: String
}

/// Deel van een commando: tekst of een literal (voor 8-bit-data en APPEND).
public enum IMAPCommandPart: Sendable {
    case text(String)
    case literal([UInt8])
}

/// Laag niveau: één IMAP-verbinding, één commando tegelijk.
public actor IMAPConnection {
    private let stream: ByteStream
    private let reader: LineReader
    private var tagCounter = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var capabilities: Set<String> = []

    public init(stream: ByteStream) {
        self.stream = stream
        self.reader = LineReader(stream)
    }

    // MARK: - Slot

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: - Lezen

    /// Leest één volledige respons, met ingebedde literals.
    func readRawResponse() async throws -> [UInt8] {
        var out: [UInt8] = []
        while true {
            let line = try await reader.readLine()
            out.append(contentsOf: line)
            guard let n = Self.trailingLiteralLength(line) else { return out }
            out.append(contentsOf: [0x0D, 0x0A])
            out.append(contentsOf: try await reader.readExactly(n))
        }
    }

    static func trailingLiteralLength(_ line: [UInt8]) -> Int? {
        guard line.last == UInt8(ascii: "}"), let open = line.lastIndex(of: UInt8(ascii: "{")) else { return nil }
        var digits = line[(open + 1)..<(line.count - 1)]
        if digits.last == UInt8(ascii: "+") { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return Int(String(decoding: digits, as: UTF8.self))
    }

    // MARK: - Openen

    /// Leest de begroeting en haalt de capabilities op.
    public func open() async throws {
        let greeting = try await readRawResponse()
        let parsed = Self.parseUntagged(greeting)
        guard case .condition(let status, let code, let text)? = parsed else {
            throw IMAPError.unexpectedGreeting(String(decoding: greeting, as: UTF8.self))
        }
        if status == "BYE" { throw IMAPError.bye(text) }
        if let code, code.uppercased().hasPrefix("CAPABILITY ") {
            capabilities = Set(code.split(separator: " ").dropFirst().map { $0.uppercased() })
        } else {
            _ = try await execute("CAPABILITY")
        }
    }

    public func hasCapability(_ c: String) -> Bool { capabilities.contains(c.uppercased()) }

    // MARK: - Commando's

    public func execute(_ command: String) async throws -> IMAPResponse {
        try await execute([.text(command)])
    }

    public func execute(_ parts: [IMAPCommandPart]) async throws -> IMAPResponse {
        await acquire()
        defer { release() }
        let tag = nextTag()
        try await sendParts(tag: tag, parts)
        return try await collect(tag: tag)
    }

    private func nextTag() -> String {
        tagCounter += 1
        return "L\(tagCounter)"
    }

    private func sendParts(tag: String, _ parts: [IMAPCommandPart]) async throws {
        let literalPlus = capabilities.contains("LITERAL+") || capabilities.contains("LITERAL-")
        var pending: [UInt8] = Array((tag + " ").utf8)
        for part in parts {
            switch part {
            case .text(let t):
                pending.append(contentsOf: Array(t.utf8))
            case .literal(let bytes):
                pending.append(contentsOf: Array("{\(bytes.count)\(literalPlus ? "+" : "")}\r\n".utf8))
                try await stream.send(pending)
                pending = []
                if !literalPlus {
                    // wacht op "+"-vervolg; tussentijdse ongetagde responsen negeren we hier
                    while true {
                        let resp = try await readRawResponse()
                        if resp.first == UInt8(ascii: "+") { break }
                        if resp.starts(with: Array((tag + " ").utf8)) {
                            let (status, _, text) = Self.parseTagged(resp, tag: tag)
                            throw status == "NO" ? IMAPError.no(text) : IMAPError.bad(text)
                        }
                    }
                }
                pending.append(contentsOf: bytes)
            }
        }
        pending.append(contentsOf: [0x0D, 0x0A])
        try await stream.send(pending)
    }

    private func collect(tag: String) async throws -> IMAPResponse {
        var untagged: [IMAPUntagged] = []
        let tagPrefix = Array((tag + " ").utf8)
        while true {
            let raw = try await readRawResponse()
            if raw.starts(with: tagPrefix) {
                let (status, code, text) = Self.parseTagged(raw, tag: tag)
                absorbCapabilities(code: code, untagged: untagged)
                switch status {
                case "OK": return IMAPResponse(untagged: untagged, code: code, text: text)
                case "NO": throw IMAPError.no(text)
                default: throw IMAPError.bad(text)
                }
            }
            if raw.first == UInt8(ascii: "+") { continue }
            if let u = Self.parseUntagged(raw) { untagged.append(u) }
        }
    }

    private func absorbCapabilities(code: String?, untagged: [IMAPUntagged]) {
        for u in untagged {
            if case .capability(let caps) = u { capabilities = Set(caps.map { $0.uppercased() }) }
        }
        if let code, code.uppercased().hasPrefix("CAPABILITY ") {
            capabilities = Set(code.split(separator: " ").dropFirst().map { $0.uppercased() })
        }
    }

    // MARK: - IDLE

    private var idleTag: String?

    /// Stuurt DONE als er een IDLE loopt die nog niet beëindigd is. Mag vanuit een timer
    /// of bij annulering komen; de leeslus in idle() leest daarna de tagged OK.
    private func endIdle() async {
        guard idleTag != nil else { return }
        idleTag = nil
        try? await stream.send(Array("DONE\r\n".utf8))
    }

    /// IDLE tot de server iets meldt (EXISTS/EXPUNGE/FETCH), tot `timeout`, of tot de taak
    /// geannuleerd wordt. Geeft de ontvangen meldingen terug. Er is altijd maar één lezer.
    public func idle(timeout: Duration = .seconds(25 * 60)) async throws -> [IMAPUntagged] {
        await acquire()
        defer { release() }
        let tag = nextTag()
        try await stream.send(Array("\(tag) IDLE\r\n".utf8))
        let first = try await readRawResponse()
        guard first.first == UInt8(ascii: "+") else {
            let (_, _, text) = Self.parseTagged(first, tag: tag)
            throw IMAPError.bad("IDLE geweigerd: \(text)")
        }
        idleTag = tag
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.endIdle()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            var events: [IMAPUntagged] = []
            let tagPrefix = Array((tag + " ").utf8)
            while true {
                let raw = try await readRawResponse()
                if raw.starts(with: tagPrefix) {
                    idleTag = nil
                    let (status, _, text) = Self.parseTagged(raw, tag: tag)
                    if status != "OK" { throw IMAPError.bad(text) }
                    return events
                }
                guard let u = Self.parseUntagged(raw) else { continue }
                events.append(u)
                switch u {
                case .exists, .expunge, .fetch:
                    await endIdle()
                case .condition("BYE", _, let text):
                    throw IMAPError.bye(text)
                default:
                    break
                }
            }
        } onCancel: {
            Task { await self.endIdle() }
        }
    }

    public func close() async {
        await stream.close()
    }

    // MARK: - Parsen

    static func parseTagged(_ raw: [UInt8], tag: String) -> (String, String?, String) {
        var t = IMAPTokenizer(raw, pos: tag.utf8.count + 1)
        let status = t.readAtom().uppercased()
        let (code, text) = parseRespText(&t)
        return (status, code, text)
    }

    static func parseRespText(_ t: inout IMAPTokenizer) -> (String?, String) {
        t.skipSpaces()
        var code: String?
        if t.peek() == UInt8(ascii: "[") {
            let rest = t.rest()
            if let close = rest.firstIndex(of: "]") {
                code = String(rest[rest.index(after: rest.startIndex)..<close])
                let text = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
                return (code, text)
            }
            return (nil, rest)
        }
        return (code, t.rest())
    }

    public static func parseUntagged(_ raw: [UInt8]) -> IMAPUntagged? {
        guard raw.count >= 2, raw[0] == UInt8(ascii: "*"), raw[1] == 0x20 else { return nil }
        var t = IMAPTokenizer(raw, pos: 2)
        let first = t.readAtom()
        let upper = first.uppercased()
        switch upper {
        case "OK", "NO", "BAD", "BYE", "PREAUTH":
            let (code, text) = parseRespText(&t)
            return .condition(status: upper, code: code, text: text)
        case "CAPABILITY":
            return .capability(t.rest().split(separator: " ").map(String.init))
        case "LIST", "LSUB":
            guard let attrs = try? t.readValue().asList,
                  let delim = try? t.readValue(),
                  let name = try? t.readValue().asString else { return .other(String(decoding: raw, as: UTF8.self)) }
            return .list(attributes: attrs.compactMap(\.asString), delimiter: delim.asString, name: name)
        case "SEARCH":
            return .search(t.rest().split(separator: " ").compactMap { Int($0) })
        case "FLAGS":
            let flags = (try? t.readValue().asList)?.compactMap(\.asString) ?? []
            return .flags(flags)
        case "STATUS":
            guard let name = try? t.readValue().asString,
                  let items = try? t.readValue().asList else { return .other(String(decoding: raw, as: UTF8.self)) }
            var values: [String: Int] = [:]
            var i = 0
            while i + 1 < items.count {
                if let k = items[i].asString, let v = items[i + 1].asInt { values[k.uppercased()] = v }
                i += 2
            }
            return .status(mailbox: name, values: values)
        default:
            if let n = Int(first) {
                t.skipSpaces()
                let kind = t.readAtom().uppercased()
                switch kind {
                case "EXISTS": return .exists(n)
                case "RECENT": return .recent(n)
                case "EXPUNGE": return .expunge(n)
                case "FETCH":
                    guard let items = try? t.readValue().asList else { return .other(String(decoding: raw, as: UTF8.self)) }
                    var attrs: [String: IMAPValue] = [:]
                    var i = 0
                    while i + 1 < items.count {
                        if let k = items[i].asString { attrs[k.uppercased()] = items[i + 1] }
                        i += 2
                    }
                    return .fetch(seq: n, attributes: attrs)
                default:
                    return .other(String(decoding: raw, as: UTF8.self))
                }
            }
            return .other(String(decoding: raw, as: UTF8.self))
        }
    }
}
