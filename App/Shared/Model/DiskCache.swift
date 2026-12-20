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

    /// Wist de kopie van dit account (de submappen van andere accounts blijven staan).
    func removeAll() {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent != "accounts" {
            try? FileManager.default.removeItem(at: item)
        }
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("berichten"), withIntermediateDirectories: true)
    }
}
