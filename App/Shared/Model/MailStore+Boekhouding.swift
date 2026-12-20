import Foundation
import MailtijdKit

extension MailStore {
    /// Stuurt openstaande facturen door naar het boekhoudadres van dit account
    /// (instelling `bookkeepingAddress`) en boekt ze daarna ($MT_geboekt), zodat ze
    /// uit `adminItems` verdwijnen. Versturen gaat direct, zonder de "Ongedaan maken"-
    /// vertraging van gewone mail: dit is een bewuste klik. Ongedaan maken draait
    /// alleen het boeken terug; het versturen kan niet terug.
    func sendToBookkeeping(_ items: [AdminItem]) async {
        let acc = account()
        let address = acc.bookkeepingAddress.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !items.isEmpty else { return }
        var sent: [AdminItem] = []
        for item in items {
            bookkeepingBusy.insert(item.message.id)
            defer { bookkeepingBusy.remove(item.message.id) }
            do {
                try await forwardToBookkeeping(item.message, to: address, from: acc)
                sent.append(item)
            } catch {
                // Wat al verstuurd is, boeken we toch; de rest blijft openstaan.
                lastError = Self.describe(error)
                break
            }
        }
        guard !sent.isEmpty else { return }
        await setBooked(sent, booked: true)
        // setBooked zet zelf een undo ("geboekt"); die vervangen we door alleen het
        // boeken terug te draaien. Lukt het boeken niet, dan blijft alles staan.
        let sentIDs = Set(sent.map(\.id))
        guard adminItems.allSatisfy({ !sentIDs.contains($0.id) }) else { return }
        let n = sent.count
        undo = (n == 1 ? "Doorgestuurd naar boekhouding" : "\(n) doorgestuurd naar boekhouding", { [weak self] in
            await self?.setBooked(sent, booked: false)
        })
    }

    /// Variant voor één bericht (bv. vanuit MessageView).
    func sendToBookkeeping(_ message: MessageSummary) async {
        await sendToBookkeeping([AdminItem(account: accountID, mailbox: message.mailbox, message: message)])
    }

    /// Bouwt de doorstuur-mail: van het eigen adres naar de boekhouding, onderwerp
    /// "Factuur: <origineel>", korte tekst met afzender en datum, en de zichtbare
    /// bijlagen. Heeft de mail geen bijlage, dan gaat de originele mail mee als
    /// `factuur.eml` (message/rfc822, ruwe bytes).
    private func forwardToBookkeeping(_ message: MessageSummary, to address: String, from acc: AccountSettings) async throws {
        let bytes = try await body(for: message)
        let parsed = ParsedMessage.parse(bytes)
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateStyle = .long
        f.timeStyle = .short
        let sender = message.from.first.map { "\($0.displayName) <\($0.address)>" } ?? "(onbekend)"
        let subject = message.subject.isEmpty ? "(geen onderwerp)" : message.subject
        let text = "Doorgestuurd naar de boekhouding.\n\nVan: \(sender)\nDatum: \(f.string(from: message.date))"
        var out = OutgoingMessage(
            from: acc.fromAddress,
            to: [EmailAddress(address: address)],
            subject: "Factuur: \(subject)",
            body: text
        )
        let attachments = parsed.visibleAttachments
        if attachments.isEmpty {
            out.attachments = [(filename: "factuur.eml", mimeType: "message/rfc822", data: bytes)]
        } else {
            out.attachments = attachments.map { (filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
        }
        try await send(out)
    }
}
