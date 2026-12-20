import Foundation
import MailtijdKit

struct ToolError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

/// De gereedschappen die Claude ziet, en hun uitvoering.
@MainActor
final class Tools {
    let config: Config
    private var imap: IMAPClient?
    private var mailboxes: [Mailbox] = []
    private var calendarsCache: [RemoteCalendar] = []

    init(config: Config) { self.config = config }

    // MARK: - Beschrijving

    static let instructions = """
    Soverin-mail en -agenda van Thijs (thijs@datawijs.nl). Mail via IMAP/SMTP, agenda via CalDAV \
    (Nextcloud). Tijden zonder tijdzone zijn Nederlandse tijd. Bij afspraken met genodigden mailt \
    de server zelf uitnodigingen, wijzigingen en afzeggingen. Verstuur mail, uitnodigingen of \
    antwoorden alleen als de gebruiker dat vraagt; maak bij twijfel een concept (mail_create_draft).
    """

    private static func tool(_ name: String, _ description: String, _ props: [String: Any], required: [String] = [],
                             readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": props, "required": required],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": !readOnly],
        ]
    }
    private static func s(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func i(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
    private static func b(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    private static func list(_ d: String) -> [String: Any] { ["type": "array", "items": ["type": "string"], "description": d] }

    private static let folderHelp = "Map: een rol (inbox, sent, drafts, archive, trash, junk) of een pad zoals 'Archives/2026'. Standaard inbox."
    private static let addrHelp = "Adressen, als 'naam@domein.nl' of 'Naam <naam@domein.nl>'."
    private static let timeHelp = "ISO 8601, bv. 2026-12-21T10:00 (Nederlandse tijd) of 2026-12-21 voor een hele dag."

    static let definitions: [[String: Any]] = [
        tool("mail_list_folders", "Alle mailmappen met hun rol, aantal berichten en ongelezen.", [:], readOnly: true),
        tool("mail_search", "Zoek mail in één map (in onderwerp, afzender, ontvangers en tekst). Zonder query: de nieuwste berichten. Geeft per bericht folder en uid voor mail_read.",
             ["query": s("Zoektekst; leeg = nieuwste."), "folder": s(folderHelp), "limit": i("Max aantal (standaard 20, max 100)."),
              "unread_only": b("Alleen ongelezen.")], readOnly: true),
        tool("mail_read", "Lees één bericht: koppen, tekst en bijlagen (namen).",
             ["folder": s(folderHelp), "uid": i("uid uit mail_search.")], required: ["uid"], readOnly: true),
        tool("mail_send", "Verstuur een mail vanaf thijs@datawijs.nl (kopie in Verzonden). Met reply_to_uid wordt het een antwoord in hetzelfde gesprek, met citaat.",
             ["to": list(addrHelp), "cc": list(addrHelp), "bcc": list(addrHelp), "subject": s("Onderwerp; bij een antwoord standaard 'Re: …'."),
              "body": s("Tekst (platte tekst)."), "reply_to_folder": s(folderHelp), "reply_to_uid": i("Het bericht waarop je antwoordt."),
              "reply_all": b("Bij een antwoord: ook alle andere ontvangers.")], required: ["body"]),
        tool("mail_create_draft", "Zet een mail klaar in Concepten (niet versturen). Zelfde velden als mail_send.",
             ["to": list(addrHelp), "cc": list(addrHelp), "bcc": list(addrHelp), "subject": s("Onderwerp."), "body": s("Tekst."),
              "reply_to_folder": s(folderHelp), "reply_to_uid": i("Het bericht waarop je antwoordt."), "reply_all": b("Allen beantwoorden.")],
             required: ["body"]),
        tool("mail_move", "Verplaats berichten naar een andere map (bv. archive of trash). Geef uids, of all=true voor de hele map.",
             ["folder": s(folderHelp), "uids": ["type": "array", "items": ["type": "integer"], "description": "uids"],
              "all": b("true = alle berichten in de map verplaatsen."), "to_folder": s("Doelmap (rol of pad).")],
             required: ["to_folder"]),
        tool("mail_create_folder", "Maak een map aan, bv. 'INBOX/Klanten'.",
             ["path": s("Volledig pad van de nieuwe map; submappen met '/'.")], required: ["path"]),
        tool("mail_delete_folder", "Verwijder een lege map zonder submappen. Verplaats eerst de berichten (mail_move all=true).",
             ["path": s("Pad uit mail_list_folders.")], required: ["path"], destructive: true),
        tool("mail_mark", "Markeer berichten als (on)gelezen en/of met (zonder) vlag.",
             ["folder": s(folderHelp), "uids": ["type": "array", "items": ["type": "integer"], "description": "uids"],
              "read": b("true = gelezen, false = ongelezen."), "flagged": b("true = vlag, false = geen vlag."),
              "add_labels": list("IMAP-keywords om toe te voegen, bv. $MT_kennis."), "remove_labels": list("IMAP-keywords om weg te halen.")],
             required: ["uids"]),
        tool("mail_respond_invite", "Beantwoord een uitnodiging die als mail binnenkwam (zie 'invite' in mail_read): zet hem in de agenda (niet bij weigeren) en mail de organisator.",
             ["folder": s(folderHelp), "uid": i("uid van de uitnodigingsmail."),
              "response": ["type": "string", "enum": ["accepted", "tentative", "declined"], "description": "Antwoord."],
              "comment": s("Bericht aan de organisator."), "send_response": b("false = alleen in je eigen agenda. Standaard true.")],
             required: ["uid", "response"]),
        tool("calendar_list_calendars", "Alle agenda's.", [:], readOnly: true),
        tool("calendar_events", "Afspraken in een periode (herhalingen uitgevouwen), met organisator, genodigden en jouw antwoord.",
             ["from": s(timeHelp + " Standaard vandaag."), "to": s(timeHelp + " Standaard 7 dagen na from."),
              "query": s("Alleen afspraken met deze tekst in titel, locatie of notities."), "calendar": s("Alleen deze agenda (naam).")], readOnly: true),
        tool("calendar_create_event", "Maak een afspraak. Met genodigden stuurt de server uitnodigingen vanaf thijs@datawijs.nl.",
             ["summary": s("Titel."), "start": s(timeHelp), "end": s(timeHelp + " Standaard 1 uur na start; bij een hele dag exclusief (de dag erna)."),
              "all_day": b("Hele dag."), "location": s("Locatie."), "notes": s("Beschrijving."), "attendees": list(addrHelp),
              "meeting_url": s("Vergaderlink."), "calendar": s("Agenda (naam); standaard de hoofdagenda.")], required: ["summary", "start"]),
        tool("calendar_update_event", "Wijzig een afspraak (alleen de meegegeven velden). Bij jouw afspraken met genodigden krijgen zij een update.",
             ["uid": s("uid uit calendar_events."), "occurrence_start": s("Start van het voorkomen, om de afspraak sneller te vinden."),
              "summary": s("Titel."), "start": s(timeHelp), "end": s(timeHelp), "all_day": b("Hele dag."), "location": s("Locatie."),
              "notes": s("Beschrijving."), "attendees": list("Nieuwe lijst genodigden (vervangt de oude).")], required: ["uid"]),
        tool("calendar_delete_event", "Verwijder een afspraak (bij jouw afspraken met genodigden krijgen zij een afzegging).",
             ["uid": s("uid uit calendar_events."), "occurrence_start": s("Start van het voorkomen."),
              "only_this": b("Bij een reeks: alleen dit voorkomen (occurrence_start verplicht).")], required: ["uid"], destructive: true),
        tool("calendar_respond", "Antwoord op een uitnodiging: accepteren, voorlopig of weigeren.",
             ["uid": s("uid uit calendar_events."), "occurrence_start": s("Start van het voorkomen."),
              "response": ["type": "string", "enum": ["accepted", "tentative", "declined"], "description": "Antwoord."],
              "comment": s("Bericht aan de organisator."), "send_response": b("false = alleen in je eigen agenda, de organisator krijgt niets. Standaard true.")],
             required: ["uid", "response"]),
    ]

    // MARK: - Uitvoeren

    func call(_ name: String, _ a: [String: Any]) async throws -> [String: Any] {
        switch name {
        case "mail_list_folders": return try await listFolders()
        case "mail_search": return try await search(a)
        case "mail_read": return try await read(a)
        case "mail_send": return try await sendOrDraft(a, draft: false)
        case "mail_create_draft": return try await sendOrDraft(a, draft: true)
        case "mail_move": return try await move(a)
        case "mail_mark": return try await mark(a)
        case "mail_create_folder": return try await createFolder(a)
        case "mail_delete_folder": return try await deleteFolder(a)
        case "mail_respond_invite": return try await respondToInviteMail(a)
        case "calendar_list_calendars": return try await listCalendars()
        case "calendar_events": return try await events(a)
        case "calendar_create_event": return try await createEvent(a)
        case "calendar_update_event": return try await updateEvent(a)
        case "calendar_delete_event": return try await deleteEvent(a)
        case "calendar_respond": return try await respond(a)
        default: throw ToolError("Onbekend gereedschap: \(name)")
        }
    }

    // MARK: - Mail

    private var connector: Connector {
        #if canImport(Network)
        NetworkConnector()
        #else
        PlainTCPConnector()
        #endif
    }

    private func mailPassword() throws -> String {
        guard let pw = Secrets.password(.mail) else { throw ToolError("Geen mailwachtwoord. Draai `soverin-mcp login` in een terminal.") }
        return pw
    }

    /// Voert iets uit op de IMAP-verbinding; bij een verbroken verbinding één keer opnieuw.
    private func withIMAP<T: Sendable>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        for attempt in 0..<2 {
            do {
                let c: IMAPClient
                if let imap { c = imap } else {
                    c = try await IMAPClient.connect(endpoint: Endpoint(host: config.imapHost, port: config.imapPort, tls: true),
                                                     credentials: MailCredentials(username: config.email, password: try mailPassword()),
                                                     connector: connector)
                    imap = c
                }
                return try await body(c)
            } catch {
                imap = nil
                if attempt == 1 || error is ToolError { throw error }
            }
        }
        throw ToolError("IMAP niet bereikbaar")
    }

    private func loadMailboxes() async throws -> [Mailbox] {
        if mailboxes.isEmpty { mailboxes = try await withIMAP { try await $0.listMailboxes() } }
        return mailboxes
    }

    private func folder(_ value: Any?) async throws -> String {
        let v = (value as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        if v.isEmpty || v.lowercased() == "inbox" { return "INBOX" }
        let boxes = try await loadMailboxes()
        if let role = MailboxRole(rawValue: v.lowercased()), let m = boxes.first(where: { $0.role == role }) { return m.path }
        if let m = boxes.first(where: { $0.path.caseInsensitiveCompare(v) == .orderedSame || $0.displayName.caseInsensitiveCompare(v) == .orderedSame }) { return m.path }
        throw ToolError("Map '\(v)' bestaat niet. Zie mail_list_folders.")
    }

    private func listFolders() async throws -> [String: Any] {
        let boxes = try await loadMailboxes()
        var out: [[String: Any]] = []
        for m in boxes where m.isSelectable {
            var d: [String: Any] = ["path": m.path]
            if let r = m.role { d["role"] = r.rawValue }
            if let n = try? await withIMAP({ try await $0.counts(m.path) }) {
                d["messages"] = n.messages
                d["unread"] = n.unseen
            }
            out.append(d)
        }
        return ["folders": out]
    }

    private func summary(_ m: MessageSummary) -> [String: Any] {
        var d: [String: Any] = [
            "folder": m.mailbox, "uid": Int(m.uid), "date": Self.iso(m.date), "subject": m.subject,
            "from": m.from.map(Self.addr), "to": m.to.map(Self.addr), "unread": !m.isSeen,
        ]
        if !m.cc.isEmpty { d["cc"] = m.cc.map(Self.addr) }
        if m.isFlagged { d["flagged"] = true }
        if m.hasAttachments { d["has_attachments"] = true }
        let labels = m.flags.filter { !$0.hasPrefix("\\") }.sorted()
        if !labels.isEmpty { d["labels"] = labels }
        if let p = m.preview, !p.isEmpty { d["preview"] = String(p.prefix(200)) }
        return d
    }

    private func search(_ a: [String: Any]) async throws -> [String: Any] {
        let box = try await folder(a["folder"])
        let limit = min(max(Self.int(a["limit"]) ?? 20, 1), 100)
        let query = (a["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let unreadOnly = a["unread_only"] as? Bool ?? false
        var found: [MessageSummary]
        if query.isEmpty && !unreadOnly {
            found = try await withIMAP { try await $0.fetchRecent(mailbox: box, limit: limit) }
        } else {
            let uids = try await withIMAP { try await $0.search(mailbox: box, text: query) }
            let pick = Array(uids.sorted().suffix(unreadOnly ? 500 : limit))
            found = pick.isEmpty ? [] : try await withIMAP { try await $0.fetchSummaries(mailbox: box, uids: pick) }
            if unreadOnly { found = found.filter { !$0.isSeen } }
        }
        found.sort { $0.date > $1.date }
        return ["folder": box, "messages": found.prefix(limit).map(summary)]
    }

    private func fetch(_ box: String, _ uid: UInt32) async throws -> ParsedMessage {
        let raw = try await withIMAP { try await $0.fetchRaw(mailbox: box, uid: uid) }
        guard !raw.isEmpty else { throw ToolError("Bericht \(uid) niet gevonden in \(box).") }
        return ParsedMessage.parse(raw)
    }

    private func read(_ a: [String: Any]) async throws -> [String: Any] {
        let box = try await folder(a["folder"])
        guard let uid = Self.int(a["uid"]) else { throw ToolError("uid ontbreekt") }
        let p = try await fetch(box, UInt32(uid))
        var text = p.plainText ?? p.html.map(HTMLText.toPlain) ?? ""
        if text.count > 30_000 { text = String(text.prefix(30_000)) + "\n[… ingekort]" }
        var d: [String: Any] = [
            "folder": box, "uid": uid, "subject": p.subject, "from": p.from.map(Self.addr), "to": p.to.map(Self.addr), "body": text,
        ]
        if !p.cc.isEmpty { d["cc"] = p.cc.map(Self.addr) }
        if let date = p.date { d["date"] = Self.iso(date) }
        if let id = p.messageID { d["message_id"] = id }
        if let ics = p.calendarInvite, let e = ICalendarDocument.events(from: ics).first {
            var inv: [String: Any] = ["uid": e.uid, "summary": e.summary, "all_day": e.isAllDay,
                                      "start": e.isAllDay ? Self.day(e.start) : Self.iso(e.start), "end": e.isAllDay ? Self.day(e.end) : Self.iso(e.end)]
            if let o = e.organizer { inv["organizer"] = Self.addr(o) }
            if let l = e.location, !l.isEmpty { inv["location"] = l }
            if ics.uppercased().contains("METHOD:CANCEL") { inv["cancelled"] = true }
            d["invite"] = inv
        }
        let files = p.visibleAttachments
        if !files.isEmpty { d["attachments"] = files.map { ["filename": $0.filename, "type": $0.mimeType, "size": $0.data.count] } }
        return d
    }

    private func sendOrDraft(_ a: [String: Any], draft: Bool) async throws -> [String: Any] {
        var to = Self.addresses(a["to"]), cc = Self.addresses(a["cc"])
        let bcc = Self.addresses(a["bcc"])
        var subject = a["subject"] as? String ?? ""
        var body = (a["body"] as? String ?? "") + config.signatureBlock
        var inReplyTo: String?, references: [String] = []
        var original: (box: String, uid: UInt32)?
        if let uid = Self.int(a["reply_to_uid"]) {
            let box = try await folder(a["reply_to_folder"])
            let o = try await fetch(box, UInt32(uid))
            original = (box, UInt32(uid))
            if to.isEmpty { to = (o.replyTo.isEmpty ? o.from : o.replyTo).filter { !config.isMine($0.address) } }
            if a["reply_all"] as? Bool == true {
                let seen = Set((to + cc).map { $0.address.lowercased() })
                cc += (o.to + o.cc).filter { !config.isMine($0.address) && !seen.contains($0.address.lowercased()) }
            }
            if subject.isEmpty { subject = MessageBuilder.replySubject(o.subject) }
            inReplyTo = o.messageID
            references = o.references + [o.messageID].compactMap { $0 }
            body += "\n\n" + MessageBuilder.quotedReplyBody(original: o)
        }
        guard draft || !(to + cc + bcc).isEmpty else { throw ToolError("Geen ontvangers.") }
        let m = OutgoingMessage(from: config.me, to: to, cc: cc, bcc: bcc, subject: subject, body: body,
                                inReplyTo: inReplyTo, references: references)
        let (bytes, _) = MessageBuilder.build(m)
        let boxes = try await loadMailboxes()
        if draft {
            guard let drafts = boxes.first(where: { $0.role == .drafts })?.path else { throw ToolError("Geen map Concepten gevonden.") }
            try await withIMAP { try await $0.append(mailbox: drafts, message: bytes, flags: ["\\Seen", "\\Draft"]) }
            return ["saved_to": drafts, "subject": subject, "to": to.map(Self.addr)]
        }
        try await SMTPClient.send(message: bytes, from: config.email, recipients: m.envelopeRecipients,
                                  endpoint: Endpoint(host: config.smtpHost, port: config.smtpPort, tls: true),
                                  credentials: MailCredentials(username: config.email, password: try mailPassword()), connector: connector)
        if let sent = boxes.first(where: { $0.role == .sent })?.path {
            _ = try? await withIMAP { try await $0.append(mailbox: sent, message: bytes, flags: ["\\Seen"]) }
        }
        if let original {
            _ = try? await withIMAP { try await $0.setFlags(mailbox: original.box, uids: [original.uid], add: true, flags: ["\\Answered"]) }
        }
        return ["sent": true, "subject": subject, "to": to.map(Self.addr), "cc": cc.map(Self.addr)]
    }

    private func send(_ m: OutgoingMessage) async throws {
        let (bytes, _) = MessageBuilder.build(m)
        try await SMTPClient.send(message: bytes, from: config.email, recipients: m.envelopeRecipients,
                                  endpoint: Endpoint(host: config.smtpHost, port: config.smtpPort, tls: true),
                                  credentials: MailCredentials(username: config.email, password: try mailPassword()), connector: connector)
        if let sent = try await loadMailboxes().first(where: { $0.role == .sent })?.path {
            _ = try? await withIMAP { try await $0.append(mailbox: sent, message: bytes, flags: ["\\Seen"]) }
        }
    }

    private func uids(_ v: Any?) -> [UInt32] {
        ((v as? [Any]) ?? []).compactMap { Self.int($0) }.map { UInt32($0) }
    }

    private func move(_ a: [String: Any]) async throws -> [String: Any] {
        // Zonder doel valt folder() terug op INBOX; dat mag hier nooit stilletjes gebeuren.
        guard let doel = a["to_folder"] as? String, !doel.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError("to_folder ontbreekt: geef de doelmap (rol of pad).")
        }
        let box = try await folder(a["folder"]), target = try await folder(doel)
        guard box != target else { throw ToolError("Bron en doel zijn dezelfde map.") }
        var list = uids(a["uids"])
        if a["all"] as? Bool == true {
            list = try await withIMAP { try await $0.allUIDs(mailbox: box) }
            if list.isEmpty { return ["moved": 0, "to": target] }
        }
        guard !list.isEmpty else { throw ToolError("Geen uids (of geef all=true).") }
        // In stukken, zodat een grote map niet in één opdracht hoeft.
        for start in stride(from: 0, to: list.count, by: 500) {
            let chunk = Array(list[start..<min(start + 500, list.count)])
            try await withIMAP { try await $0.move(mailbox: box, uids: chunk, to: target) }
        }
        return ["moved": list.count, "to": target]
    }

    private func createFolder(_ a: [String: Any]) async throws -> [String: Any] {
        let path = ((a["path"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { throw ToolError("Geen pad.") }
        try await withIMAP { try await $0.createMailbox(path) }
        mailboxes = []
        return ["created": path]
    }

    private func deleteFolder(_ a: [String: Any]) async throws -> [String: Any] {
        let path = try await folder(a["path"])
        let boxes = try await loadMailboxes()
        guard let box = boxes.first(where: { $0.path == path }) else { throw ToolError("Map '\(path)' bestaat niet.") }
        guard path != "INBOX", box.role == nil else { throw ToolError("'\(path)' is een standaardmap; die verwijder ik niet.") }
        let subs = boxes.filter { $0.path.hasPrefix(path + "/") }.map(\.path)
        guard subs.isEmpty else { throw ToolError("'\(path)' heeft nog submappen: \(subs.joined(separator: ", ")). Verwijder die eerst.") }
        let n = try await withIMAP { try await $0.counts(path) }
        guard n.messages == 0 else { throw ToolError("'\(path)' bevat nog \(n.messages) berichten. Verplaats ze eerst.") }
        try await withIMAP { try await $0.deleteMailbox(path) }
        mailboxes = []
        return ["deleted": path]
    }

    private func mark(_ a: [String: Any]) async throws -> [String: Any] {
        let box = try await folder(a["folder"])
        let list = uids(a["uids"])
        guard !list.isEmpty else { throw ToolError("Geen uids.") }
        if let read = a["read"] as? Bool {
            try await withIMAP { try await $0.setFlags(mailbox: box, uids: list, add: read, flags: ["\\Seen"]) }
        }
        if let flagged = a["flagged"] as? Bool {
            try await withIMAP { try await $0.setFlags(mailbox: box, uids: list, add: flagged, flags: ["\\Flagged"]) }
        }
        // Eigen labels: alleen geldige keywords (geen \-systeemvlaggen, geen spaties of haakjes).
        func keywords(_ v: Any?) -> [String] {
            ((v as? [Any]) ?? []).compactMap { $0 as? String }.filter { k in
                !k.isEmpty && !k.hasPrefix("\\") && !k.contains(where: { " ()[]{}%*\"\\".contains($0) })
            }
        }
        let add = keywords(a["add_labels"]), remove = keywords(a["remove_labels"])
        if !add.isEmpty { try await withIMAP { try await $0.setFlags(mailbox: box, uids: list, add: true, flags: add) } }
        if !remove.isEmpty { try await withIMAP { try await $0.setFlags(mailbox: box, uids: list, add: false, flags: remove) } }
        return ["updated": list.count]
    }

    // MARK: - Agenda

    private func caldav() throws -> CalDAVClient {
        guard let url = URL(string: config.caldavURL), !config.caldavUsername.isEmpty else {
            throw ToolError("Agenda niet ingesteld. Draai `soverin-mcp login`.")
        }
        guard let pw = Secrets.password(.agenda) else { throw ToolError("Geen agendawachtwoord. Draai `soverin-mcp login`.") }
        return CalDAVClient(baseURL: url, credentials: MailCredentials(username: config.caldavUsername, password: pw))
    }

    private func calendars() async throws -> [RemoteCalendar] {
        if calendarsCache.isEmpty {
            let c = try caldav()
            let home = try await c.discoverCalendarHome()
            calendarsCache = try await c.listCalendars(home: home)
        }
        return calendarsCache
    }

    private func calendar(named name: String?) async throws -> RemoteCalendar {
        let all = try await calendars()
        if let name, !name.isEmpty {
            guard let c = all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw ToolError("Agenda '\(name)' bestaat niet.") }
            return c
        }
        // Zoals Mailtijd: de eerste beschrijfbare op alfabet (bij Soverin: "Calendar").
        let writable = all.filter { !$0.readOnly }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !config.defaultCalendar.isEmpty, let c = writable.first(where: { $0.name == config.defaultCalendar }) { return c }
        guard let c = writable.first else { throw ToolError("Geen beschrijfbare agenda.") }
        return c
    }

    private func listCalendars() async throws -> [String: Any] {
        ["calendars": try await calendars().map { ["name": $0.name, "read_only": $0.readOnly] }]
    }

    private func occurrenceDict(_ o: EventOccurrence, calendar: String) -> [String: Any] {
        let e = o.event
        var d: [String: Any] = [
            "uid": e.uid, "calendar": calendar, "summary": e.summary,
            "start": e.isAllDay ? Self.day(o.start) : Self.iso(o.start),
            "end": e.isAllDay ? Self.day(o.end) : Self.iso(o.end), "all_day": e.isAllDay,
        ]
        if e.rrule != nil || e.recurrenceID != nil { d["recurring"] = true }
        if let l = e.location, !l.isEmpty { d["location"] = l }
        if let u = e.conferenceURL { d["meeting_url"] = u.absoluteString }
        if let n = e.notes, !n.isEmpty { d["notes"] = String(n.prefix(1500)) }
        if e.isCancelled { d["cancelled"] = true }
        if let org = e.organizer {
            d["organizer"] = Self.addr(org)
            d["i_am_organizer"] = config.isMine(org.address)
        }
        if !e.attendees.isEmpty {
            d["attendees"] = e.attendees.map { ["address": Self.addr($0.address), "response": Self.status($0.status)] }
            if let mine = e.attendees.first(where: { config.isMine($0.address.address) }) { d["my_response"] = Self.status(mine.status) }
        }
        return d
    }

    private func events(_ a: [String: Any]) async throws -> [String: Any] {
        let cal = Calendar.current
        let from = Self.date(a["from"])?.date ?? cal.startOfDay(for: Date())
        var to = Self.date(a["to"])?.date ?? cal.date(byAdding: .day, value: 7, to: from)!
        if let t = Self.date(a["to"]), t.dateOnly { to = cal.date(byAdding: .day, value: 1, to: t.date)! }
        let query = (a["query"] as? String ?? "").lowercased()
        let filter = a["calendar"] as? String
        let c = try caldav()
        var out: [(Date, [String: Any])] = []
        for rc in try await calendars() where filter == nil || rc.name.caseInsensitiveCompare(filter!) == .orderedSame {
            let remote = try await c.events(in: rc.url, from: from, to: to)
            for r in remote {
                for o in EventExpander.expand(ICalendarDocument.events(from: r.ics), calendarID: rc.id, from: from, to: to) {
                    if !query.isEmpty, ![o.event.summary, o.event.location ?? "", o.event.notes ?? ""].contains(where: { $0.lowercased().contains(query) }) { continue }
                    out.append((o.start, occurrenceDict(o, calendar: rc.name)))
                }
            }
        }
        return ["from": Self.iso(from), "to": Self.iso(to), "events": out.sorted { $0.0 < $1.0 }.map(\.1)]
    }

    /// Zoekt een afspraak op uid, in een venster rond `around` (of een ruim venster).
    private func find(_ a: [String: Any]) async throws -> (calendar: RemoteCalendar, remote: RemoteEvent, occurrence: EventOccurrence) {
        guard let uid = a["uid"] as? String, !uid.isEmpty else { throw ToolError("uid ontbreekt") }
        let around = Self.date(a["occurrence_start"])?.date
        let cal = Calendar.current
        let from = around.map { cal.date(byAdding: .day, value: -1, to: $0)! } ?? cal.date(byAdding: .day, value: -120, to: Date())!
        let to = around.map { cal.date(byAdding: .day, value: 2, to: $0)! } ?? cal.date(byAdding: .day, value: 540, to: Date())!
        let c = try caldav()
        for rc in try await calendars() {
            for r in try await c.events(in: rc.url, from: from, to: to) {
                let evs = ICalendarDocument.events(from: r.ics)
                guard evs.first?.uid == uid else { continue }
                let occ = EventExpander.expand(evs, calendarID: rc.id, from: from, to: to)
                let pick = around.flatMap { t in occ.min { abs($0.start.timeIntervalSince(t)) < abs($1.start.timeIntervalSince(t)) } } ?? occ.first
                if let pick { return (rc, r, pick) }
            }
        }
        throw ToolError("Afspraak \(uid) niet gevonden\(around == nil ? " (geef occurrence_start mee als hij ver weg ligt)" : "").")
    }

    private func createEvent(_ a: [String: Any]) async throws -> [String: Any] {
        guard let summary = a["summary"] as? String, let s = Self.date(a["start"]) else { throw ToolError("summary en start zijn verplicht") }
        let allDay = (a["all_day"] as? Bool) ?? s.dateOnly
        let cal = Calendar.current
        let start = allDay ? cal.startOfDay(for: s.date) : s.date
        let end = Self.date(a["end"])?.date ?? (allDay ? cal.date(byAdding: .day, value: 1, to: start)! : start.addingTimeInterval(3600))
        guard end > start else { throw ToolError("end moet na start liggen") }
        let people = Self.addresses(a["attendees"])
        let rc = try await calendar(named: a["calendar"] as? String)
        guard !rc.readOnly else { throw ToolError("Agenda \(rc.name) is alleen-lezen.") }
        var attendees = people
        if !people.isEmpty, !people.contains(where: { config.isMine($0.address) }) { attendees.insert(config.me, at: 0) }
        let draft = EventDraft(summary: summary, location: a["location"] as? String, notes: a["notes"] as? String,
                               start: start, end: end, isAllDay: allDay, timeZone: .current,
                               attendees: people.isEmpty ? nil : attendees, organizer: people.isEmpty ? nil : config.me,
                               meetingURL: a["meeting_url"] as? String)
        let uid = UUID().uuidString
        let url = CalDAVClient.newEventURL(in: rc.url, uid: uid)
        let ics = ICalWriter.newEvent(draft, uid: uid)
        let c = try caldav()
        _ = try await c.put(ics, at: url, etag: nil)
        let invited = try await inviteIfNeeded(people, url: url, sent: ics, summary: summary)
        return ["created": true, "uid": uid, "calendar": rc.name, "start": allDay ? Self.day(start) : Self.iso(start),
                "end": allDay ? Self.day(end) : Self.iso(end), "invitations": invited]
    }

    /// Stuurt de server geen uitnodigingen (geen SCHEDULE-STATUS), dan mailen we ze zelf.
    private func inviteIfNeeded(_ people: [EmailAddress], url: URL, sent: String, summary: String) async throws -> String {
        let others = people.filter { !config.isMine($0.address) }
        guard !others.isEmpty else { return "geen genodigden" }
        let stored = (try? await caldav().get(at: url)) ?? nil
        if let stored, ICalWriter.serverScheduled(ics: stored) { return "verstuurd door de server" }
        guard let request = ICalWriter.scheduling(ics: stored ?? sent, method: "REQUEST") else { return "niet verstuurd" }
        var m = OutgoingMessage(from: config.me, to: others, subject: "Uitnodiging: " + summary, body: "Je bent uitgenodigd voor: \(summary)" + config.signatureBlock)
        m.calendar = (method: "REQUEST", ics: request)
        try await send(m)
        return "verstuurd per mail"
    }

    private func updateEvent(_ a: [String: Any]) async throws -> [String: Any] {
        let (rc, r, o) = try await find(a)
        guard !rc.readOnly else { throw ToolError("Agenda \(rc.name) is alleen-lezen.") }
        let e = o.event
        let allDay = (a["all_day"] as? Bool) ?? Self.date(a["start"])?.dateOnly ?? e.isAllDay
        let start = Self.date(a["start"])?.date ?? o.start
        var end = Self.date(a["end"])?.date ?? start.addingTimeInterval(o.end.timeIntervalSince(o.start))
        if end <= start { end = start.addingTimeInterval(allDay ? 86400 : 3600) }
        let mineOrNone = e.organizer.map { config.isMine($0.address) } ?? true
        var attendees: [EmailAddress]? = nil
        if a["attendees"] != nil {
            guard mineOrNone else { throw ToolError("Je bent niet de organisator; genodigden wijzigen kan alleen de organisator.") }
            let people = Self.addresses(a["attendees"])
            attendees = people.isEmpty ? [] : (people.contains { config.isMine($0.address) } ? people : [config.me] + people)
        }
        let draft = EventDraft(summary: a["summary"] as? String ?? e.summary,
                               location: a["location"] as? String ?? e.location, notes: a["notes"] as? String ?? e.notes,
                               start: start, end: end, isAllDay: allDay, timeZone: e.timeZone,
                               attendees: attendees, organizer: (attendees?.isEmpty == false) ? config.me : nil)
        guard let ics = ICalWriter.update(ics: r.ics, with: draft) else { throw ToolError("Wijzigen mislukt.") }
        _ = try await caldav().put(ics, at: r.url, etag: r.etag)
        var result: [String: Any] = ["updated": true, "uid": e.uid]
        if mineOrNone, let people = ICalendarDocument.events(from: ics).first?.attendees.map(\.address), !people.isEmpty {
            result["invitations"] = try await inviteIfNeeded(people, url: r.url, sent: ics, summary: draft.summary)
        }
        return result
    }

    private func deleteEvent(_ a: [String: Any]) async throws -> [String: Any] {
        let (rc, r, o) = try await find(a)
        guard !rc.readOnly else { throw ToolError("Agenda \(rc.name) is alleen-lezen.") }
        let c = try caldav()
        if a["only_this"] as? Bool == true {
            guard o.event.rrule != nil || o.event.recurrenceID != nil, a["occurrence_start"] != nil,
                  let ics = ICalWriter.excludeOccurrence(ics: r.ics, originalStart: o.originalStart) else {
                throw ToolError("only_this kan alleen bij een terugkerende afspraak, met occurrence_start.")
            }
            _ = try await c.put(ics, at: r.url, etag: r.etag)
            return ["deleted": "alleen \(Self.iso(o.start))", "uid": o.event.uid]
        }
        try await c.delete(at: r.url, etag: r.etag)
        let others = o.event.attendees.map(\.address).filter { !config.isMine($0.address) }
        var cancel = "geen genodigden"
        if let org = o.event.organizer, config.isMine(org.address), !others.isEmpty {
            if ICalWriter.serverScheduled(ics: r.ics) { cancel = "afzegging door de server" }
            else if let ics = ICalWriter.scheduling(ics: r.ics, method: "CANCEL") {
                var m = OutgoingMessage(from: config.me, to: others, subject: "Afgezegd: " + o.event.summary, body: "Deze afspraak gaat niet door." + config.signatureBlock)
                m.calendar = (method: "CANCEL", ics: ics)
                try await send(m)
                cancel = "afzegging per mail"
            }
        }
        return ["deleted": true, "uid": o.event.uid, "cancellation": cancel]
    }

    private func respond(_ a: [String: Any]) async throws -> [String: Any] {
        let (_, r, o) = try await find(a)
        let status: Attendee.Status = switch a["response"] as? String {
        case "accepted": .accepted
        case "tentative": .tentative
        case "declined": .declined
        default: throw ToolError("response moet accepted, tentative of declined zijn")
        }
        guard let organizer = o.event.organizer, !config.isMine(organizer.address) else { throw ToolError("Dit is geen uitnodiging van iemand anders.") }
        let me = o.event.attendees.map(\.address.address).first { config.isMine($0) } ?? config.email
        let comment = (a["comment"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sendIt = a["send_response"] as? Bool ?? true
        guard let ics = ICalWriter.setParticipation(ics: r.ics, attendee: me, status: status) else { throw ToolError("Antwoord opslaan mislukt.") }
        let c = try caldav()
        let serverReplies = !ICalWriter.organizerIsClientScheduled(ics: r.ics)
        // De server antwoordt zelf, tenzij we een eigen mail (met bericht) sturen of niets willen sturen.
        if sendIt && comment.isEmpty && serverReplies {
            _ = try await c.put(ics, at: r.url, etag: r.etag)
            return ["response": Self.status(status), "sent": "door de server"]
        }
        if serverReplies, let quiet = ICalWriter.setOrganizerScheduleAgent(ics: ics, client: true) {
            let etag = try await c.put(quiet, at: r.url, etag: r.etag)
            if let back = ICalWriter.setOrganizerScheduleAgent(ics: quiet, client: false) { _ = try? await c.put(back, at: r.url, etag: etag) }
        } else {
            _ = try await c.put(ics, at: r.url, etag: r.etag)
        }
        guard sendIt else { return ["response": Self.status(status), "sent": "niet (alleen in je agenda)"] }
        guard let reply = ICalWriter.reply(to: r.ics, attendee: me, name: config.displayName, status: status,
                                           comment: comment.isEmpty ? nil : comment) else { throw ToolError("Antwoord maken mislukt.") }
        let (prefix, verb): (String, String) = switch status {
        case .accepted: ("Geaccepteerd", "accepteert")
        case .tentative: ("Voorlopig", "accepteert voorlopig")
        default: ("Geweigerd", "weigert")
        }
        var body = "\(config.displayName.isEmpty ? me : config.displayName) \(verb) \"\(o.event.summary)\".\n"
        if !comment.isEmpty { body += "\n\(comment)\n" }
        var m = OutgoingMessage(from: config.me, to: [organizer], subject: "\(prefix): \(o.event.summary)", body: body + config.signatureBlock)
        m.calendar = (method: "REPLY", ics: reply)
        try await send(m)
        return ["response": Self.status(status), "sent": "per mail aan \(organizer.address)"]
    }

    private static func parseStatus(_ v: Any?) throws -> Attendee.Status {
        switch v as? String {
        case "accepted": .accepted
        case "tentative": .tentative
        case "declined": .declined
        default: throw ToolError("response moet accepted, tentative of declined zijn")
        }
    }

    /// Uitnodiging uit een mail: in de agenda zetten (met de server stil) en zelf antwoorden.
    private func respondToInviteMail(_ a: [String: Any]) async throws -> [String: Any] {
        let box = try await folder(a["folder"])
        guard let uid = Self.int(a["uid"]) else { throw ToolError("uid ontbreekt") }
        let status = try Self.parseStatus(a["response"])
        let p = try await fetch(box, UInt32(uid))
        guard let ics = p.calendarInvite, let e = ICalendarDocument.events(from: ics).first else { throw ToolError("Dit bericht bevat geen uitnodiging.") }
        guard let organizer = e.organizer, !config.isMine(organizer.address) else { throw ToolError("Uitnodiging zonder (andere) organisator.") }
        let me = e.attendees.map(\.address.address).first { config.isMine($0) } ?? config.email
        let c = try caldav()
        var stored = "niet in de agenda gezet"
        let existing = try? await find(["uid": e.uid, "occurrence_start": Self.iso(e.start)])
        if status == .declined {
            if let existing, let upd = ICalWriter.setParticipation(ics: existing.remote.ics, attendee: me, status: .declined),
               let quiet = ICalWriter.setOrganizerScheduleAgent(ics: upd, client: true) {
                _ = try await c.put(quiet, at: existing.remote.url, etag: existing.remote.etag)
                stored = "als geweigerd gemarkeerd in \(existing.calendar.name)"
            }
        } else {
            guard let prepared = ICalWriter.prepareImport(ics: ics, attendee: me, status: status) else { throw ToolError("Uitnodiging lezen mislukt.") }
            if let existing {
                _ = try await c.put(prepared, at: existing.remote.url, etag: existing.remote.etag)
                stored = "bijgewerkt in \(existing.calendar.name)"
            } else {
                let rc = try await calendar(named: nil)
                let safe = e.uid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
                _ = try await c.put(prepared, at: rc.url.appendingPathComponent(safe + ".ics"), etag: nil)
                stored = "gezet in \(rc.name)"
            }
        }
        let comment = (a["comment"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var sent = "niet (alleen in je agenda)"
        if a["send_response"] as? Bool ?? true {
            guard let reply = ICalWriter.reply(to: ics, attendee: me, name: config.displayName, status: status,
                                               comment: comment.isEmpty ? nil : comment) else { throw ToolError("Antwoord maken mislukt.") }
            try await mailReply(to: organizer, summary: e.summary, status: status, comment: comment, me: me, ics: reply,
                                inReplyTo: p.messageID, references: p.references)
            sent = "per mail aan \(organizer.address)"
        }
        _ = try? await withIMAP { try await $0.setFlags(mailbox: box, uids: [UInt32(uid)], add: true, flags: ["\\Seen", "\\Answered"]) }
        return ["response": Self.status(status), "calendar": stored, "sent": sent, "summary": e.summary]
    }

    private func mailReply(to organizer: EmailAddress, summary: String, status: Attendee.Status, comment: String, me: String, ics: String,
                           inReplyTo: String? = nil, references: [String] = []) async throws {
        let (prefix, verb): (String, String) = switch status {
        case .accepted: ("Geaccepteerd", "accepteert")
        case .tentative: ("Voorlopig", "accepteert voorlopig")
        default: ("Geweigerd", "weigert")
        }
        var body = "\(config.displayName.isEmpty ? me : config.displayName) \(verb) \"\(summary)\".\n"
        if !comment.isEmpty { body += "\n\(comment)\n" }
        var m = OutgoingMessage(from: config.me, to: [organizer], subject: "\(prefix): \(summary)", body: body + config.signatureBlock,
                                inReplyTo: inReplyTo, references: references + [inReplyTo].compactMap { $0 })
        m.calendar = (method: "REPLY", ics: ics)
        try await send(m)
    }

    // MARK: - Hulpjes

    static func addr(_ a: EmailAddress) -> String {
        if let n = a.name, !n.isEmpty { return "\(n) <\(a.address)>" }
        return a.address
    }

    static func addresses(_ v: Any?) -> [EmailAddress] {
        let parts: [String] = (v as? [Any])?.compactMap { $0 as? String } ?? ((v as? String).map { [$0] } ?? [])
        return parts.flatMap { AddressParser.parseList($0) }.filter { $0.address.contains("@") }
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func status(_ s: Attendee.Status) -> String {
        switch s {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        case .delegated: "delegated"
        case .needsAction: "no_response"
        }
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// ISO 8601 met of zonder tijdzone (zonder = lokale tijd), of alleen een datum.
    static func date(_ v: Any?) -> (date: Date, dateOnly: Bool)? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return (d, false) }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return (d, false) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return (d, false) }
        }
        f.dateFormat = "yyyy-MM-dd"
        if let d = f.date(from: s) { return (d, true) }
        return nil
    }
}
