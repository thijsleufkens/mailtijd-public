import Foundation

public struct MailCredentials: Sendable, Codable, Hashable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// Wat de app met IMAP doet, zonder protocoldetails.
public actor IMAPClient {
    public let connection: IMAPConnection
    public private(set) var selected: String?

    public init(connection: IMAPConnection) {
        self.connection = connection
    }

    /// Verbinden, begroeting lezen en inloggen.
    public static func connect(endpoint: Endpoint, credentials: MailCredentials, connector: Connector) async throws -> IMAPClient {
        let stream = try await connector.connect(to: endpoint)
        let conn = IMAPConnection(stream: stream)
        try await conn.open()
        let client = IMAPClient(connection: conn)
        try await client.login(credentials)
        return client
    }

    func login(_ c: MailCredentials) async throws {
        if IMAPQuote.canQuote(c.username) && IMAPQuote.canQuote(c.password) {
            _ = try await connection.execute("LOGIN \(IMAPQuote.quote(c.username)) \(IMAPQuote.quote(c.password))")
        } else {
            _ = try await connection.execute([
                .text("LOGIN "), .literal(Array(c.username.utf8)), .text(" "), .literal(Array(c.password.utf8)),
            ])
        }
        // Na LOGIN kunnen de capabilities veranderen; als de server ze niet meestuurde, opnieuw vragen.
        let rev1 = await connection.hasCapability("IMAP4REV1")
        let rev2 = await connection.hasCapability("IMAP4REV2")
        if !rev1 && !rev2 {
            _ = try await connection.execute("CAPABILITY")
        }
    }

    public func logout() async {
        _ = try? await connection.execute("LOGOUT")
        await connection.close()
    }

    // MARK: - Mappen

    public func listMailboxes() async throws -> [Mailbox] {
        let special = await connection.hasCapability("SPECIAL-USE")
        let cmd = special ? "LIST \"\" \"*\" RETURN (SPECIAL-USE)" : "LIST \"\" \"*\""
        let resp = try await connection.execute(cmd)
        var boxes: [Mailbox] = []
        for u in resp.untagged {
            guard case .list(let attrs, let delim, let name) = u else { continue }
            boxes.append(Mailbox(path: name, delimiter: delim, attributes: attrs, role: Self.role(for: name, attributes: attrs)))
        }
        return Self.sorted(boxes)
    }

    static func role(for name: String, attributes: [String]) -> MailboxRole? {
        let lower = Set(attributes.map { $0.lowercased() })
        if name.uppercased() == "INBOX" { return .inbox }
        if lower.contains("\\sent") { return .sent }
        if lower.contains("\\drafts") { return .drafts }
        if lower.contains("\\trash") { return .trash }
        if lower.contains("\\junk") { return .junk }
        if lower.contains("\\archive") { return .archive }
        if lower.contains("\\all") { return .all }
        if lower.contains("\\flagged") { return .flagged }
        // Terugval op namen (o.a. na een import uit Microsoft 365)
        let n = ModifiedUTF7.decode(name).lowercased()
        let leaf = n.split(separator: "/").last.map(String.init) ?? n
        switch leaf {
        case "sent", "sent items", "sent messages", "verzonden", "verzonden items": return .sent
        case "drafts", "concepten": return .drafts
        case "trash", "deleted items", "deleted messages", "prullenbak", "verwijderde items": return .trash
        case "junk", "spam", "junk e-mail", "ongewenste e-mail": return .junk
        case "archive", "archief": return .archive
        default: return nil
        }
    }

    static func sorted(_ boxes: [Mailbox]) -> [Mailbox] {
        let order: [MailboxRole] = [.inbox, .drafts, .sent, .archive, .junk, .trash]
        // Een submap hoort bij zijn standaardmap (INBOX/Klanten direct onder de inbox).
        func rank(_ m: Mailbox) -> Int {
            if let r = m.role, let i = order.firstIndex(of: r) { return i }
            let d = m.delimiter ?? "/"
            for parent in boxes where parent.role != nil && m.path.hasPrefix(parent.path + d) {
                if let r = parent.role, let i = order.firstIndex(of: r) { return i }
            }
            return order.count
        }
        return boxes.sorted { a, b in
            let ia = rank(a), ib = rank(b)
            if ia != ib { return ia < ib }
            return ModifiedUTF7.decode(a.path).localizedStandardCompare(ModifiedUTF7.decode(b.path)) == .orderedAscending
        }
    }

    public func select(_ mailbox: String, readOnly: Bool = false) async throws -> MailboxStatus {
        let resp = try await connection.execute("\(readOnly ? "EXAMINE" : "SELECT") \(Self.mailboxArg(mailbox))")
        selected = mailbox
        var status = MailboxStatus(exists: 0, uidValidity: 0, uidNext: nil, unseen: nil)
        for u in resp.untagged {
            switch u {
            case .exists(let n): status.exists = n
            case .condition(_, let code?, _):
                let parts = code.split(separator: " ")
                if parts.count == 2, let v = UInt32(parts[1]) {
                    switch parts[0].uppercased() {
                    case "UIDVALIDITY": status.uidValidity = v
                    case "UIDNEXT": status.uidNext = v
                    case "UNSEEN": status.unseen = Int(v)
                    default: break
                    }
                }
            default: break
            }
        }
        return status
    }

    /// Map aanmaken; bestaat hij al, dan is dat ook goed.
    public func createMailbox(_ name: String) async throws {
        do {
            _ = try await connection.execute("CREATE \(Self.mailboxArg(ModifiedUTF7.encode(name)))")
        } catch IMAPError.no(let t) where t.uppercased().contains("EXISTS") {
            return
        }
    }

    /// Map verwijderen. De server weigert dat meestal als er nog submappen zijn.
    public func deleteMailbox(_ path: String) async throws {
        if selected == path {
            _ = try? await connection.execute("CLOSE")
            selected = nil
        }
        _ = try await connection.execute("DELETE \(Self.mailboxArg(path))")
    }

    /// Aantal berichten en ongelezen berichten, zonder de map te openen.
    public func counts(_ mailbox: String) async throws -> (messages: Int, unseen: Int) {
        let resp = try await connection.execute("STATUS \(Self.mailboxArg(mailbox)) (MESSAGES UNSEEN)")
        for u in resp.untagged {
            if case .status(_, let values) = u { return (values["MESSAGES"] ?? 0, values["UNSEEN"] ?? 0) }
        }
        return (0, 0)
    }

    /// Alle UID's in een map.
    public func allUIDs(mailbox: String) async throws -> [UInt32] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute("UID SEARCH ALL")
        var uids: [UInt32] = []
        for u in resp.untagged {
            if case .search(let ns) = u { uids.append(contentsOf: ns.map { UInt32($0) }) }
        }
        return uids.sorted()
    }

    /// UID's van ongelezen berichten in een map.
    public func unseenUIDs(mailbox: String) async throws -> [UInt32] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute("UID SEARCH UNSEEN")
        var uids: [UInt32] = []
        for u in resp.untagged {
            if case .search(let ns) = u { uids.append(contentsOf: ns.map { UInt32($0) }) }
        }
        return uids.sorted()
    }

    public func unseenCount(_ mailbox: String) async throws -> Int {
        let resp = try await connection.execute("STATUS \(Self.mailboxArg(mailbox)) (UNSEEN)")
        for u in resp.untagged {
            if case .status(_, let values) = u { return values["UNSEEN"] ?? 0 }
        }
        return 0
    }

    static func mailboxArg(_ name: String) -> String {
        IMAPQuote.quote(name)
    }

    // MARK: - Berichten

    /// De nieuwste `limit` berichten van de geselecteerde map, nieuwste eerst.
    public func fetchRecent(mailbox: String, limit: Int) async throws -> [MessageSummary] {
        let status = try await select(mailbox)
        guard status.exists > 0 else { return [] }
        let from = max(1, status.exists - limit + 1)
        return try await fetchSummaries(set: "\(from):*", byUID: false, mailbox: mailbox)
    }

    /// Berichten met UID groter dan `uid` (voor verversen).
    public func fetchNewer(mailbox: String, than uid: UInt32) async throws -> [MessageSummary] {
        _ = try await select(mailbox)
        let all = try await fetchSummaries(set: "\(uid + 1):*", byUID: true, mailbox: mailbox)
        // "n:*" geeft altijd minstens het laatste bericht, ook als dat ouder is
        return all.filter { $0.uid > uid }
    }

    /// Alleen de vlaggen, om lees-/sterstatus van gecachte berichten bij te werken.
    public func fetchFlags(mailbox: String, uids: ClosedRange<UInt32>) async throws -> [UInt32: Set<String>] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute("UID FETCH \(uids.lowerBound):\(uids.upperBound) (UID FLAGS)")
        var out: [UInt32: Set<String>] = [:]
        for u in resp.untagged {
            guard case .fetch(_, let a) = u, let uid = a["UID"]?.asInt else { continue }
            out[UInt32(uid)] = Self.flags(a["FLAGS"])
        }
        return out
    }

    func fetchSummaries(set: String, byUID: Bool, mailbox: String) async throws -> [MessageSummary] {
        let preview = await connection.hasCapability("PREVIEW")
        var items = "UID FLAGS INTERNALDATE RFC822.SIZE ENVELOPE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS (\(Self.hintHeaders.joined(separator: " ")))]"
        if preview { items += " PREVIEW" }
        let resp = try await connection.execute("\(byUID ? "UID " : "")FETCH \(set) (\(items))")
        var out: [MessageSummary] = []
        for u in resp.untagged {
            guard case .fetch(_, let a) = u, var s = Self.summary(from: a, mailbox: mailbox) else { continue }
            Self.applyHints(&s, attributes: a)
            out.append(s)
        }
        return out.sorted { $0.date > $1.date }
    }

    static let hintHeaders = ["REFERENCES", "LIST-ID", "LIST-UNSUBSCRIBE", "LIST-UNSUBSCRIBE-POST", "PRECEDENCE", "AUTO-SUBMITTED", "X-AUTO-RESPONSE-SUPPRESS"]

    /// Vult references/isMailingList/isAutomated uit de opgehaalde headervelden.
    static func applyHints(_ s: inout MessageSummary, attributes a: [String: IMAPValue]) {
        guard let raw = a.first(where: { $0.key.hasPrefix("BODY[HEADER.FIELDS") })?.value.asBytes else { return }
        let h = MIMEHeaders.parse(raw[...])
        s.references = (h["References"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init).filter { $0.hasPrefix("<") }
        let precedence = (h["Precedence"] ?? "").lowercased()
        s.isMailingList = h["List-Id"] != nil || h["List-Unsubscribe"] != nil || precedence == "bulk" || precedence == "list"
        s.listUnsubscribe = h["List-Unsubscribe"]
        s.listUnsubscribePost = h["List-Unsubscribe-Post"]
        let auto = (h["Auto-Submitted"] ?? "no").lowercased()
        s.isAutomated = (auto != "no" && !auto.isEmpty) || precedence == "junk" || h["X-Auto-Response-Suppress"] != nil
    }

    static func summary(from a: [String: IMAPValue], mailbox: String) -> MessageSummary? {
        guard let uid = a["UID"]?.asInt else { return nil }
        let env = a["ENVELOPE"]?.asList ?? []
        func field(_ i: Int) -> IMAPValue? { i < env.count ? env[i] : nil }
        func text(_ i: Int) -> String? {
            guard let b = field(i)?.asBytes else { return nil }
            return EncodedWord.decode(Charset.decode(b, charset: "utf-8"))
        }
        let internalDate = a["INTERNALDATE"]?.asString.flatMap(MailDate.parseInternalDate)
        let headerDate = text(0).flatMap(MailDate.parse)
        var previewText: String?
        if let p = a["PREVIEW"]?.asBytes {
            previewText = Charset.decode(p, charset: "utf-8").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return MessageSummary(
            mailbox: mailbox,
            uid: UInt32(uid),
            subject: text(1) ?? "",
            from: addresses(field(2)),
            to: addresses(field(5)),
            cc: addresses(field(6)),
            replyTo: addresses(field(4)),
            date: headerDate ?? internalDate ?? Date(timeIntervalSince1970: 0),
            flags: flags(a["FLAGS"]),
            size: a["RFC822.SIZE"]?.asInt ?? 0,
            messageID: text(9),
            inReplyTo: text(8),
            preview: previewText,
            hasAttachments: a["BODYSTRUCTURE"].map(hasAttachments) ?? false
        )
    }

    /// Vlaggen zonder de sessievlag \Recent (die zegt de gebruiker niets).
    static func flags(_ v: IMAPValue?) -> Set<String> {
        Set((v?.asList ?? []).compactMap(\.asString).filter { $0.caseInsensitiveCompare("\\Recent") != .orderedSame })
    }

    /// ENVELOPE-adressen: (naam adl mailbox host); host NIL markeert groepsgrenzen.
    static func addresses(_ v: IMAPValue?) -> [EmailAddress] {
        guard let list = v?.asList else { return [] }
        var out: [EmailAddress] = []
        for item in list {
            guard let parts = item.asList, parts.count >= 4,
                  let mailbox = parts[2].asBytes, let host = parts[3].asBytes else { continue }
            let name = parts[0].asBytes.map { EncodedWord.decode(Charset.decode($0, charset: "utf-8")) }
            let address = String(decoding: mailbox, as: UTF8.self) + "@" + String(decoding: host, as: UTF8.self)
            out.append(EmailAddress(name: name, address: address))
        }
        return out
    }

    /// Een bijlage = een deel met disposition "attachment", of een niet-tekst-deel met
    /// bestandsnaam buiten multipart/related.
    static func hasAttachments(_ v: IMAPValue) -> Bool {
        guard let parts = v.asList, !parts.isEmpty else { return false }
        if parts[0].asList != nil {
            // multipart: kinderen tot het eerste niet-lijst-element (het subtype)
            let subtype = parts.first { $0.asList == nil }?.asString?.uppercased()
            let children = parts.prefix { $0.asList != nil }
            if subtype == "RELATED" {
                return children.dropFirst().contains { child in
                    guard let c = child.asList else { return false }
                    return dispositionIsAttachment(c)
                }
            }
            return children.contains(where: hasAttachments)
        }
        if dispositionIsAttachment(parts) { return true }
        let type = parts[0].asString?.uppercased() ?? ""
        if type != "TEXT" && type != "MULTIPART" {
            if let params = parts.count > 2 ? parts[2].asList : nil {
                var i = 0
                while i + 1 < params.count {
                    if params[i].asString?.uppercased() == "NAME" { return true }
                    i += 2
                }
            }
        }
        return false
    }

    static func dispositionIsAttachment(_ parts: [IMAPValue]) -> Bool {
        // De disposition is een lijst ("ATTACHMENT" (...)) ergens in de extensiedata.
        for p in parts.dropFirst(7) {
            if let l = p.asList, let first = l.first?.asString, first.uppercased() == "ATTACHMENT" { return true }
        }
        return false
    }

    /// Het volledige bericht, zonder het als gelezen te markeren.
    public func fetchRaw(mailbox: String, uid: UInt32) async throws -> [UInt8] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute("UID FETCH \(uid) (UID BODY.PEEK[])")
        for u in resp.untagged {
            if case .fetch(_, let a) = u, a["UID"]?.asInt == Int(uid), let body = a["BODY[]"]?.asBytes { return body }
        }
        throw IMAPError.no("bericht \(uid) niet gevonden")
    }

    // MARK: - Wijzigen

    public func setFlags(mailbox: String, uids: [UInt32], add: Bool, flags: [String]) async throws {
        guard !uids.isEmpty else { return }
        if selected != mailbox { _ = try await select(mailbox) }
        let set = Self.uidSet(uids)
        _ = try await connection.execute("UID STORE \(set) \(add ? "+" : "-")FLAGS.SILENT (\(flags.joined(separator: " ")))")
    }

    public func move(mailbox: String, uids: [UInt32], to target: String) async throws {
        guard !uids.isEmpty else { return }
        if selected != mailbox { _ = try await select(mailbox) }
        let set = Self.uidSet(uids)
        if await connection.hasCapability("MOVE") {
            _ = try await connection.execute("UID MOVE \(set) \(Self.mailboxArg(target))")
        } else {
            _ = try await connection.execute("UID COPY \(set) \(Self.mailboxArg(target))")
            _ = try await connection.execute("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
            if await connection.hasCapability("UIDPLUS") {
                _ = try await connection.execute("UID EXPUNGE \(set)")
            } else {
                _ = try await connection.execute("EXPUNGE")
            }
        }
    }

    /// Bericht toevoegen aan een map (Verzonden, Concepten).
    public func append(mailbox: String, message: [UInt8], flags: [String] = ["\\Seen"]) async throws {
        _ = try await connection.execute([
            .text("APPEND \(Self.mailboxArg(mailbox)) (\(flags.joined(separator: " "))) "),
            .literal(message),
        ])
    }

    /// Zoeken op de server in afzender, onderwerp en tekst. Geeft UID's, nieuwste eerst.
    public func search(mailbox: String, text query: String) async throws -> [UInt32] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute([.text("UID SEARCH CHARSET UTF-8 TEXT "), .literal(Array(query.utf8))])
        var uids: [UInt32] = []
        for u in resp.untagged {
            if case .search(let ns) = u { uids.append(contentsOf: ns.map { UInt32($0) }) }
        }
        return uids.sorted(by: >)
    }

    /// UID's van berichten met deze Message-ID (bv. om een gearchiveerd bericht terug te vinden).
    public func uids(mailbox: String, messageID: String) async throws -> [UInt32] {
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute([.text("UID SEARCH CHARSET UTF-8 HEADER Message-ID "), .literal(Array(messageID.utf8))])
        var uids: [UInt32] = []
        for u in resp.untagged {
            if case .search(let ns) = u { uids.append(contentsOf: ns.map { UInt32($0) }) }
        }
        return uids.sorted()
    }

    /// Kopieert berichten naar een andere map (in Gmail: label erbij).
    public func copy(mailbox: String, uids: [UInt32], to target: String) async throws {
        guard !uids.isEmpty else { return }
        if selected != mailbox { _ = try await select(mailbox) }
        _ = try await connection.execute("UID COPY \(Self.uidSet(uids)) \(Self.mailboxArg(target))")
    }

    /// UID's met keyword `with` en zonder keyword `without` (bv. $MT_admin zonder $MT_geboekt).
    public func searchKeyword(mailbox: String, with keyword: String, without: String? = nil) async throws -> [UInt32] {
        func safe(_ k: String) -> Bool { !k.isEmpty && k.allSatisfy { $0.isLetter || $0.isNumber || "$_-".contains($0) } }
        guard safe(keyword), without.map(safe) ?? true else { throw IMAPError.protocolError("Ongeldig keyword") }
        if selected != mailbox { _ = try await select(mailbox) }
        let resp = try await connection.execute("UID SEARCH KEYWORD \(keyword)" + (without.map { " UNKEYWORD \($0)" } ?? ""))
        var uids: [UInt32] = []
        for u in resp.untagged {
            if case .search(let ns) = u { uids.append(contentsOf: ns.map { UInt32($0) }) }
        }
        return uids.sorted()
    }

    public func fetchSummaries(mailbox: String, uids: [UInt32]) async throws -> [MessageSummary] {
        guard !uids.isEmpty else { return [] }
        if selected != mailbox { _ = try await select(mailbox) }
        return try await fetchSummaries(set: Self.uidSet(uids), byUID: true, mailbox: mailbox)
    }

    /// Wacht op nieuwe post in de geselecteerde map (IDLE). Geeft true als er iets veranderde.
    public func waitForChanges(mailbox: String, timeout: Duration = .seconds(25 * 60)) async throws -> Bool {
        if selected != mailbox { _ = try await select(mailbox) }
        guard await connection.hasCapability("IDLE") else {
            try await Task.sleep(for: .seconds(120))
            return true
        }
        let events = try await connection.idle(timeout: timeout)
        return events.contains {
            switch $0 {
            case .exists, .expunge, .fetch: return true
            default: return false
            }
        }
    }

    /// Compacte UID-set: 1,2,3,7 → "1:3,7".
    static func uidSet(_ uids: [UInt32]) -> String {
        let s = Array(Set(uids)).sorted()
        var parts: [String] = []
        var i = 0
        while i < s.count {
            var j = i
            while j + 1 < s.count && s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(i == j ? "\(s[i])" : "\(s[i]):\(s[j])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }
}
