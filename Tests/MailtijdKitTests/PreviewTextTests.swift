import Testing
@testable import MailtijdKit

@Suite struct PreviewTextTests {
    @Test(arguments: [
        ("Microsoft Uw factuur controleren ================================ U kunt", "Microsoft Uw factuur controleren U kunt"),
        ("Verzonden vanuit Outlook voor iOS<https://aka.ms/o0ukef>", ""),
        ("Tot morgen! Verstuurd vanaf mijn iPhone", "Tot morgen!"),
        ("my [Quarterly Briefing](https://example.com/a?b=c) and", "my Quarterly Briefing and"),
        ("my [Quarterly Briefing](https://example.com/afgek", "my Quarterly Briefing"),
        ("Acme Inc. (http://www.example.com) Receipt", "Acme Inc. Receipt"),
        ("De foto's staan klaar <https://example.com/x>. Groet", "De foto's staan klaar. Groet"),
        ("*Thank you for using Soverin.* Attached", "Thank you for using Soverin. Attached"),
        ("Hallo\u{200B}\u{00AD}\u{034F}   daar", "Hallo daar"),
    ])
    func ruimtOp(_ ruw: String, _ schoon: String) {
        #expect(PreviewText.clean(ruw) == schoon)
    }

    /// Gewone tekst blijft precies zoals hij is.
    @Test(arguments: ["Kun je 3 * 4 * 5 uitrekenen?", "Bestand jaar_cijfers_2026.xlsx staat klaar", "10-11 uur, zaal A–B",
                      "Ik heb het pakket verzonden met PostNL", "Gezin 👨‍👩‍👧 komt mee", "Zie [bijlage 2] hieronder"])
    func laatStaan(_ tekst: String) {
        #expect(PreviewText.clean(tekst) == tekst)
    }
}
