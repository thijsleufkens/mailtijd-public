import Foundation

public struct EmailAddress: Codable, Hashable, Sendable {
    public var name: String?
    public var address: String

    public init(name: String? = nil, address: String) {
        let trimmed = name?.trimmingCharacters(in: .whitespaces)
        self.name = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.address = address
    }

    /// Naam als die er is, anders het deel vóór de @.
    public var displayName: String {
        if let name { return name }
        return address.split(separator: "@").first.map(String.init) ?? address
    }

    /// RFC 5322-vorm voor een header, met RFC 2047-codering waar nodig.
    public var headerValue: String {
        guard let name else { return address }
        return "\(HeaderEncoding.encodePhrase(name)) <\(address)>"
    }
}

public enum MailboxRole: String, Codable, Sendable, CaseIterable {
    case inbox, sent, drafts, trash, junk, archive, all, flagged
}

public struct Mailbox: Codable, Hashable, Sendable, Identifiable {
    /// Ruwe naam op de server (modified UTF-7), ook de sleutel.
    public var path: String
    public var delimiter: String?
    public var attributes: [String]
    public var role: MailboxRole?

    public var id: String { path }

    public init(path: String, delimiter: String?, attributes: [String], role: MailboxRole?) {
        self.path = path
        self.delimiter = delimiter
        self.attributes = attributes
        self.role = role
    }

    /// Leesbare naam van het laatste deel van het pad.
    public var displayName: String {
        let decoded = ModifiedUTF7.decode(path)
        if let delimiter, !delimiter.isEmpty, let last = decoded.components(separatedBy: delimiter).last {
            return last
        }
        return decoded
    }

    public var depth: Int {
        guard let delimiter, !delimiter.isEmpty else { return 0 }
        return ModifiedUTF7.decode(path).components(separatedBy: delimiter).count - 1
    }

    public var isSelectable: Bool {
        !attributes.contains { $0.caseInsensitiveCompare("\\Noselect") == .orderedSame || $0.caseInsensitiveCompare("\\NonExistent") == .orderedSame }
    }
}

public struct MessageSummary: Codable, Hashable, Sendable, Identifiable {
    public var mailbox: String
    public var uid: UInt32
    public var subject: String
    public var from: [EmailAddress]
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var date: Date
    public var flags: Set<String>
    public var size: Int
    public var messageID: String?
    public var inReplyTo: String?
    public var preview: String?
    public var hasAttachments: Bool
    /// Message-ID's uit References (oudste eerst), voor gesprekken.
    public var references: [String] = []
    /// Lijstmail of nieuwsbrief (List-Id, List-Unsubscribe of Precedence: bulk/list).
    public var isMailingList: Bool = false
    /// Automatisch verstuurd (Auto-Submitted, Precedence: junk, X-Auto-Response-Suppress).
    public var isAutomated: Bool = false
    /// Ruwe List-Unsubscribe en List-Unsubscribe-Post, voor `unsubscribe`.
    public var listUnsubscribe: String?
    public var listUnsubscribePost: String?

    /// Hoe je je voor deze lijstmail afmeldt, als dat kan.
    public var unsubscribe: Unsubscribe? {
        Unsubscribe.parse(listUnsubscribe: listUnsubscribe, listUnsubscribePost: listUnsubscribePost)
    }

    public var id: String { "\(mailbox)/\(uid)" }
    public var isSeen: Bool { flags.contains("\\Seen") }
    public var isFlagged: Bool { flags.contains("\\Flagged") }
    public var isAnswered: Bool { flags.contains("\\Answered") }

    public init(mailbox: String, uid: UInt32, subject: String, from: [EmailAddress], to: [EmailAddress], cc: [EmailAddress], replyTo: [EmailAddress] = [], date: Date, flags: Set<String>, size: Int, messageID: String?, inReplyTo: String?, preview: String?, hasAttachments: Bool) {
        self.mailbox = mailbox
        self.uid = uid
        self.subject = subject
        self.from = from
        self.to = to
        self.cc = cc
        self.replyTo = replyTo
        self.date = date
        self.flags = flags
        self.size = size
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.preview = preview
        self.hasAttachments = hasAttachments
    }
}

public struct MailboxStatus: Sendable, Equatable {
    public var exists: Int
    public var uidValidity: UInt32
    public var uidNext: UInt32?
    public var unseen: Int?
}
