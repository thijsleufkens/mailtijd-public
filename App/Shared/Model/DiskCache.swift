import Foundation
import MailtijdKit

extension MessageSummary {
    /// Stabiele sleutel voor het bestand met de volledige inhoud.
    var cacheKey: String {
        let safe = mailbox.replacingOccurrences(of: "/", with: "_")
        return "\(safe)-\(uid)"
    }
}

/// Lokale kopie, zodat de app direct iets laat zien en offline leesbaar is.
/// Alles staat in de app-container; niets gaat naar iCloud.
struct DiskCache {
    let root: URL

    /// Het eerste account gebruikt de map van vroeger; andere accounts een eigen submap.
    init(account: String = AccountSettings.firstID) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Mailtijd", isDirectory: true)
        if account != AccountSettings.firstID {
            dir = dir.appendingPathComponent("accounts", isDirectory: true).appendingPathComponent(account, isDirectory: true)
        }
        root = dir
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("berichten"), withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var r = root
        try? r.setResourceValues(values)
    }

    private func listURL(_ mailbox: String) -> URL {
        root.appendingPathComponent("lijst-" + mailbox.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    func loadList(_ mailbox: String) -> [MessageSummary] {
        guard let data = try? Data(contentsOf: listURL(mailbox)) else { return [] }
        return (try? JSONDecoder().decode([MessageSummary].self, from: data)) ?? []
    }

    func saveList(_ list: [MessageSummary], mailbox: String) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(500))) {
            try? data.write(to: listURL(mailbox), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func loadMailboxes() -> [Mailbox] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("mappen.json")) else { return [] }
        return (try? JSONDecoder().decode([Mailbox].self, from: data)) ?? []
    }

    func saveMailboxes(_ boxes: [Mailbox]) {
        if let data = try? JSONEncoder().encode(boxes) {
            try? data.write(to: root.appendingPathComponent("mappen.json"), options: .atomic)
        }
    }

    func body(for s: MessageSummary) -> [UInt8]? {
        (try? Data(contentsOf: root.appendingPathComponent("berichten/\(s.cacheKey).eml"))).map { Array($0) }
    }

    func saveBody(_ bytes: [UInt8], for s: MessageSummary) {
        try? Data(bytes).write(to: root.appendingPathComponent("berichten/\(s.cacheKey).eml"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Verzendwachtrij

    private static let outboxName = "uitgaand.json"
    private var outboxURL: URL { root.appendingPathComponent(Self.outboxName) }

    func loadOutbox() -> [QueuedMail] {
        guard let data = try? Data(contentsOf: outboxURL) else { return [] }
        return (try? JSONDecoder().decode([QueuedMail].self, from: data)) ?? []
    }

    func saveOutbox(_ list: [QueuedMail]) -> Bool {
        do {
            try JSONEncoder().encode(list).write(to: outboxURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    // MARK: - UIDVALIDITY

    private var validityURL: URL { root.appendingPathComponent("uidvalidity.json") }

    private func loadValidity() -> [String: UInt32] {
        guard let data = try? Data(contentsOf: validityURL) else { return [:] }
        return (try? JSONDecoder().decode([String: UInt32].self, from: data)) ?? [:]
    }

    /// De nummering waar de bewaarde berichten van deze map bij horen.
    func uidValidity(_ mailbox: String) -> UInt32? { loadValidity()[mailbox] }

    func setUIDValidity(_ value: UInt32, mailbox: String) {
        var all = loadValidity()
        guard value != 0, all[mailbox] != value else { return }
        all[mailbox] = value
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: validityURL, options: .atomic) }
    }

    /// Gooit de bewaarde berichten van één map weg (na hernummeren door de server).
    func removeBodies(_ mailbox: String) {
        let dir = root.appendingPathComponent("berichten")
        let prefix = mailbox.replacingOccurrences(of: "/", with: "_") + "-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(prefix) && name.hasSuffix(".eml") {
            guard UInt32(name.dropFirst(prefix.count).dropLast(4)) != nil else { continue }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    // MARK: - Agenda

    private var calendarURL: URL { root.appendingPathComponent("agenda.json") }

    func loadCalendar() -> CalendarSnapshot? {
        (try? Data(contentsOf: calendarURL)).flatMap { try? JSONDecoder().decode(CalendarSnapshot.self, from: $0) }
    }

    func saveCalendar(_ snapshot: CalendarSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: calendarURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Wist de kopie van dit account (de submappen van andere accounts blijven staan). De
    /// verzendwachtrij is geen kopie maar het enige exemplaar, en blijft dus staan.
    func removeAll() {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent != "accounts" && item.lastPathComponent != Self.outboxName {
            try? FileManager.default.removeItem(at: item)
        }
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("berichten"), withIntermediateDirectories: true)
    }
}
