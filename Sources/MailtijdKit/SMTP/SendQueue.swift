import Foundation

/// Een bericht dat klaarstaat om te versturen, als kant-en-klaar RFC 5322-bericht. Ook een
/// gewone mail in zijn bedenktijd staat hierin, zodat hij een crash of afsluiten overleeft.
public struct QueuedMail: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var sendAt: Date
    public var subject: String
    public var to: [String]
    public var recipients: [String]
    public var raw: Data
    public var inReplyTo: String?
    // Optioneel, zodat een wachtrij uit een oudere versie leesbaar blijft.
    /// Gewone mail in de bedenktijd (true) of door de gebruiker ingepland (nil/false).
    public var immediate: Bool?
    /// Gezet vlak vóór het versturen. Staat hij er bij het opstarten nog, dan is onbekend of
    /// de mail weg is.
    public var attemptedAt: Date?
    public var attempts: Int?
    /// Na een tijdelijke fout: niet eerder opnieuw proberen.
    public var retryAt: Date?
    /// Waarom hij nog niet weg is.
    public var problem: String?
    /// Wacht op de gebruiker; wordt niet vanzelf (opnieuw) verstuurd.
    public var held: Bool?

    public init(sendAt: Date, subject: String, to: [String], recipients: [String], raw: Data, inReplyTo: String? = nil, immediate: Bool = false) {
        self.sendAt = sendAt
        self.subject = subject
        self.to = to
        self.recipients = recipients
        self.raw = raw
        self.inReplyTo = inReplyTo
        self.immediate = immediate
    }

    public var isHeld: Bool { held == true }
    public var isImmediate: Bool { immediate == true }
    /// Hoort bij Uitgaand: ingepland, of een gewone mail waarvan het versturen niet lukte. Mail die
    /// alleen in zijn bedenktijd zit niet; die heeft zijn eigen balk.
    public var isWaiting: Bool { !isImmediate || problem != nil || attempts != nil }
    var dueAt: Date { max(sendAt, retryAt ?? sendAt) }
}

/// Verzendwachtrij van één account. Elk bericht gaat hooguit één keer de deur uit: er loopt één
/// poging tegelijk per bericht, en bij twijfel (verbinding weg na het versturen, app gestopt
/// tijdens een poging) blijft het staan tot de gebruiker kiest.
@MainActor
public final class SendQueue {
    public private(set) var items: [QueuedMail]
    private var inFlight: Set<UUID> = []
    private let save: ([QueuedMail]) -> Bool
    private let deliver: (QueuedMail) async throws -> Void
    private let delivered: (QueuedMail) async -> Void
    private let describe: (Error) -> String
    /// Na elke wijziging, met de nieuwe lijst.
    public var onChange: (([QueuedMail]) -> Void)?

    public static let uncertain = "Mogelijk al verstuurd: de app of verbinding stopte tijdens het versturen. Kijk in Verzonden of vraag het na voordat je opnieuw verstuurt."

    public init(items: [QueuedMail], save: @escaping ([QueuedMail]) -> Bool,
                deliver: @escaping (QueuedMail) async throws -> Void,
                delivered: @escaping (QueuedMail) async -> Void = { _ in },
                describe: @escaping (Error) -> String = { "\($0)" }) {
        self.items = items.map { item in
            guard item.attemptedAt != nil else { return item }
            var i = item
            i.held = true
            i.problem = Self.uncertain
            return i
        }
        self.save = save
        self.deliver = deliver
        self.delivered = delivered
        self.describe = describe
    }

    /// Eerstvolgende moment waarop er iets te versturen is.
    public var nextDue: Date? {
        items.filter { !$0.isHeld && !inFlight.contains($0.id) }.map(\.dueAt).min()
    }

    /// Geeft false als bewaren op schijf mislukte; het bericht staat dan alleen in het geheugen.
    @discardableResult
    public func add(_ item: QueuedMail) -> Bool {
        items.append(item)
        items.sort { $0.sendAt < $1.sendAt }
        return changed()
    }

    /// Haalt een bericht terug. Nil als het al onderweg of weg is.
    @discardableResult
    public func remove(_ id: UUID) -> QueuedMail? {
        guard !inFlight.contains(id), let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: i)
        changed()
        return item
    }

    /// De gebruiker wil een vastgehouden bericht (opnieuw) versturen.
    public func release(_ id: UUID, now: Date = Date()) {
        guard !inFlight.contains(id) else { return }
        edit(id) {
            $0.held = nil; $0.problem = nil; $0.attemptedAt = nil; $0.retryAt = nil; $0.attempts = nil
            $0.sendAt = min($0.sendAt, now)
        }
    }

    public func removeAll() {
        items.removeAll { !inFlight.contains($0.id) }
        changed()
    }

    /// Verstuurt alles wat aan de beurt is. Met `skipUndo` ook gewone mail die nog in de
    /// bedenktijd zit (bij afsluiten). Mag gerust door meer taken tegelijk aangeroepen worden.
    public func flush(now: Date = Date(), skipUndo: Bool = false) async {
        let due = items.filter { !$0.isHeld && ($0.dueAt <= now || (skipUndo && $0.isImmediate)) }.map(\.id)
        for id in due {
            // Opnieuw opzoeken: tijdens een vorige verzending kan er iets veranderd zijn.
            guard !inFlight.contains(id), let item = items.first(where: { $0.id == id }), !item.isHeld else { continue }
            await attempt(item, now: now)
        }
    }

    private func attempt(_ item: QueuedMail, now: Date) async {
        inFlight.insert(item.id)
        edit(item.id) { $0.attemptedAt = now; $0.problem = nil }
        do {
            try await deliver(item)
            inFlight.remove(item.id)
            items.removeAll { $0.id == item.id }
            changed()
            await delivered(item)
        } catch {
            inFlight.remove(item.id)
            let text = describe(error)
            edit(item.id) {
                if error as? SMTPError == .deliveryUncertain {
                    $0.held = true
                    $0.problem = Self.uncertain
                } else if Self.isPermanent(error) {
                    $0.attemptedAt = nil
                    $0.held = true
                    $0.problem = text
                } else {
                    let n = ($0.attempts ?? 0) + 1
                    $0.attemptedAt = nil
                    $0.attempts = n
                    $0.retryAt = now.addingTimeInterval(min(900, 30 * pow(2, Double(min(n, 10) - 1))))
                    $0.problem = text
                }
            }
        }
    }

    /// Fouten waarbij opnieuw proberen niets oplost.
    static func isPermanent(_ error: Error) -> Bool {
        switch error {
        case SMTPError.authenticationFailed, SMTPError.recipientRejected: return true
        case SMTPError.unexpectedReply(let code, _): return code >= 500
        default: return false
        }
    }

    private func edit(_ id: UUID, _ change: (inout QueuedMail) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        changed()
    }

    @discardableResult
    private func changed() -> Bool {
        let ok = save(items)
        onChange?(items)
        return ok
    }
}
