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

    /// Er is iets veranderd in de geopende map.
    var isChange: Bool {
        switch self {
        case .exists, .expunge, .fetch: return true
        default: return false
        }
    }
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
    private let stream: TimeLimitedStream
    private let responseTimeout: Duration
    private let reader: LineReader
    private var tagCounter = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var capabilities: Set<String> = []
    /// De map die nu open is, met wat de server er bij het openen over zei. Hoort bij de
    /// verbinding en wijzigt alleen binnen het slot, zodat map en commando bij elkaar blijven.
    public private(set) var selected: String?
    private var status = MailboxStatus(exists: 0, uidValidity: 0, uidNext: nil, unseen: nil)

    /// `responseTimeout`: zo lang mag de server zwijgen terwijl wij op antwoord wachten.
    public init(stream: ByteStream, responseTimeout: Duration = .seconds(60)) {
        let limited = TimeLimitedStream(stream, limit: responseTimeout)
        self.stream = limited
        self.responseTimeout = responseTimeout
        self.reader = LineReader(limited)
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
        return try await executeLocked(parts)
    }

    /// Voert een commando uit in `mailbox`. Openen en uitvoeren gebeuren onder hetzelfde slot:
    /// UID's gelden per map, dus een andere taak mag er nooit een SELECT tussen krijgen.
    /// `command` krijgt de status van de map; geeft hij nil, dan gebeurt er verder niets.
    @discardableResult
    public func execute(in mailbox: String, reselect: Bool = false,
                        _ command: @Sendable (MailboxStatus) -> [IMAPCommandPart]?) async throws -> IMAPResponse? {
        await acquire()
        defer { release() }
        if reselect || selected != mailbox { try await selectLocked(mailbox) }
        guard let parts = command(status) else { return nil }
        return try await executeLocked(parts)
    }

    @discardableResult
    public func execute(in mailbox: String, _ command: String) async throws -> IMAPResponse {
        try await execute(in: mailbox) { _ in [.text(command)] } ?? IMAPResponse(untagged: [], code: nil, text: "")
    }

    /// Map openen (SELECT, of EXAMINE voor alleen lezen).
    public func select(_ mailbox: String, readOnly: Bool = false) async throws -> MailboxStatus {
        await acquire()
        defer { release() }
        try await selectLocked(mailbox, readOnly: readOnly)
        return status
    }

    /// Sluit de map als hij open is (nodig vóór verwijderen).
    public func closeMailbox(_ mailbox: String) async {
        await acquire()
        defer { release() }
        guard selected == mailbox else { return }
        selected = nil
        _ = try? await executeLocked([.text("CLOSE")])
    }

    private func executeLocked(_ parts: [IMAPCommandPart]) async throws -> IMAPResponse {
        let tag = nextTag()
        try await sendParts(tag: tag, parts)
        return try await collect(tag: tag)
    }

    private func selectLocked(_ mailbox: String, readOnly: Bool = false) async throws {
        selected = nil // mislukt SELECT, dan is er volgens RFC 3501 geen map meer open
        let resp = try await executeLocked([.text("\(readOnly ? "EXAMINE" : "SELECT") \(IMAPQuote.quote(mailbox))")])
        var st = MailboxStatus(exists: 0, uidValidity: 0, uidNext: nil, unseen: nil)
        for u in resp.untagged {
            switch u {
            case .exists(let n): st.exists = n
            case .condition(_, let code?, _):
                let parts = code.split(separator: " ")
                if parts.count == 2, let v = UInt32(parts[1]) {
                    switch parts[0].uppercased() {
                    case "UIDVALIDITY": st.uidValidity = v
                    case "UIDNEXT": st.uidNext = v
                    case "UNSEEN": st.unseen = Int(v)
                    default: break
                    }
                }
            default: break
            }
        }
        status = st
        // Alleen-lezen geopend telt niet als geopend: een wijziging moet dan opnieuw SELECTen.
        if !readOnly { selected = mailbox }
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
    /// Sluit de verbinding als de server na DONE niets meer laat horen.
    private var doneTimer: Task<Void, Error>?

    /// Stuurt DONE als er een IDLE loopt die nog niet beëindigd is. Mag vanuit een timer
    /// of bij annulering komen; de leeslus in idle() leest daarna de tagged OK.
    private func endIdle() async {
        guard idleTag != nil else { return }
        idleTag = nil
        doneTimer = Task { [stream, responseTimeout] in
            try await Task.sleep(for: responseTimeout)
            await stream.expire()
        }
        try? await stream.send(Array("DONE\r\n".utf8))
    }

    /// IDLE tot de server iets meldt (EXISTS/EXPUNGE/FETCH), tot `timeout`, of tot de taak
    /// geannuleerd wordt. Geeft de ontvangen meldingen terug. Er is altijd maar één lezer.
    public func idle(in mailbox: String? = nil, timeout: Duration = .seconds(25 * 60)) async throws -> [IMAPUntagged] {
        await acquire()
        defer { release() }
        if let mailbox, selected != mailbox { try await selectLocked(mailbox) }
        let tag = nextTag()
        try await stream.send(Array("\(tag) IDLE\r\n".utf8))
        let tagPrefix = Array((tag + " ").utf8)
        var early: [IMAPUntagged] = []
        while true {
            let raw = try await readRawResponse()
            if raw.first == UInt8(ascii: "+") { break }
            if raw.starts(with: tagPrefix) {
                throw IMAPError.bad("IDLE geweigerd: \(Self.parseTagged(raw, tag: tag).2)")
            }
            // Wat er sinds het vorige commando gebeurde, mag de server vóór de "+" melden.
            if let u = Self.parseUntagged(raw) { early.append(u) }
        }
        idleTag = tag
        stream.limit = nil
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.endIdle()
        }
        defer {
            timer.cancel()
            doneTimer?.cancel()
            doneTimer = nil
            idleTag = nil
            stream.limit = responseTimeout
        }
        if early.contains(where: \.isChange) { await endIdle() }
        return try await withTaskCancellationHandler {
            var events = early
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
                if case .condition("BYE", _, let text) = u { throw IMAPError.bye(text) }
                if u.isChange { await endIdle() }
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
