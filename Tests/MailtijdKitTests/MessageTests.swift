import Foundation
import Testing
@testable import MailtijdKit

@Suite("Berichten lezen en schrijven")
struct MessageTests {
    let outlookMail = """
    From: =?utf-8?Q?Ren=C3=A9e_de_Vries?= <renee@klant.nl>\r
    To: "Leufkens, Thijs" <thijs@datawijs.nl>\r
    Subject: =?utf-8?B?T2ZmZXJ0ZSDigqwgMjAyNw==?=\r
    Date: Fri, 18 Dec 2026 16:12:00 +0100\r
    Message-ID: <x1@klant.nl>\r
    List-Unsubscribe: <mailto:uit@klant.nl>, <https://klant.nl/uit?id=1>\r
    MIME-Version: 1.0\r
    Content-Type: multipart/mixed; boundary="buiten"\r
    \r
    --buiten\r
    Content-Type: multipart/related; boundary="midden"\r
    \r
    --midden\r
    Content-Type: multipart/alternative; boundary="binnen"\r
    \r
    --binnen\r
    Content-Type: text/plain; charset="iso-8859-1"\r
    Content-Transfer-Encoding: quoted-printable\r
    \r
    Hoi Thijs,=0D=0A=0D=0AHierbij de offerte. Caf=E9 morgen?\r
    \r
    Op 17 dec. 2026 om 10:00 schreef Thijs:\r
    > eerder bericht\r
    --binnen\r
    Content-Type: text/html; charset=utf-8\r
    Content-Transfer-Encoding: base64\r
    \r
    PHA+SG9pIFRoaWpzLDwvcD48aW1nIHNyYz0iY2lkOmxvZ28xIj4=\r
    --binnen--\r
    --midden\r
    Content-Type: image/png\r
    Content-ID: <logo1>\r
    Content-Transfer-Encoding: base64\r
    \r
    iVBORw0KGgo=\r
    --midden--\r
    --buiten\r
    Content-Type: application/pdf; name="offerte.pdf"\r
    Content-Disposition: attachment; filename*=UTF-8''offerte%20%E2%82%AC.pdf\r
    Content-Transfer-Encoding: base64\r
    \r
    JVBERi0xLjQ=\r
    --buiten--\r

    """

    @Test func outlookBericht() {
        let m = ParsedMessage.parse(Array(outlookMail.utf8))
        #expect(m.subject == "Offerte € 2027")
        #expect(m.from == [EmailAddress(name: "Renée de Vries", address: "renee@klant.nl")])
        #expect(m.to == [EmailAddress(name: "Leufkens, Thijs", address: "thijs@datawijs.nl")])
        #expect(m.plainText?.hasPrefix("Hoi Thijs,\r\n\r\nHierbij de offerte. Café morgen?") == true)
        #expect(m.html == "<p>Hoi Thijs,</p><img src=\"cid:logo1\">")
        #expect(m.attachments.count == 2)
        #expect(m.visibleAttachments.map(\.filename) == ["offerte € .pdf".replacingOccurrences(of: "€ ", with: "€")])
        #expect(m.visibleAttachments.first?.data == Array("%PDF-1.4".utf8))
        #expect(m.attachments.first { $0.contentID == "logo1" }?.isInline == true)
        #expect(m.unsubscribe == .mailto(address: "uit@klant.nl", subject: "unsubscribe", body: "unsubscribe"))
        #expect(m.preview == "Hoi Thijs, Hierbij de offerte. Café morgen?")
        #expect(m.date != nil)
    }

    @Test func kaalBerichtZonderMIME() {
        let m = ParsedMessage.parse(Array("Subject: test\nFrom: a@b.nl\n\nregel 1\nregel 2\n".utf8))
        #expect(m.subject == "test")
        #expect(m.plainText == "regel 1\nregel 2\n")
        #expect(m.attachments.isEmpty)
    }

    @Test func rfc2231Vervolg() {
        let v = HeaderValueWithParams.parse("attachment; filename*0*=UTF-8''lang%C3%A9; filename*1=\"_deel.txt\"")
        #expect(v.value == "attachment")
        #expect(v.params["filename"] == "langé_deel.txt")
    }

    @Test func htmlNaarTekst() {
        let t = HTMLText.toPlain("<style>p{}</style><p>Hallo&nbsp;&amp; tot&#33;</p><br>x")
        #expect(!t.contains("p{}"))
        #expect(t.contains("Hallo\u{00A0}& tot!") || t.contains("Hallo & tot!"))
        #expect(t.hasSuffix("\nx"))
    }

    @Test func opbouwEnTerugLezen() {
        let out = OutgoingMessage(
            from: EmailAddress(name: "Thijs Leufkens", address: "thijs@datawijs.nl"),
            to: [EmailAddress(name: "Renée", address: "renee@klant.nl")],
            bcc: [EmailAddress(address: "archief@datawijs.nl")],
            subject: "Re: Offerte € 2027",
            body: "Dank je!\n.punt aan het begin\n" + String(repeating: "lang ", count: 40),
            inReplyTo: "<x1@klant.nl>",
            references: ["<x0@klant.nl>", "<x1@klant.nl>"],
            attachments: [(filename: "plan.txt", mimeType: "text/plain", data: Array("plan".utf8))]
        )
        let (bytes, mid) = MessageBuilder.build(out, date: Date(timeIntervalSince1970: 1_800_000_000), messageID: "<vast@datawijs.nl>", timeZone: TimeZone(identifier: "Europe/Amsterdam")!)
        #expect(mid == "<vast@datawijs.nl>")
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("archief@datawijs.nl")) // Bcc niet in de headers
        #expect(text.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 998 })
        let back = ParsedMessage.parse(bytes)
        #expect(back.subject == "Re: Offerte € 2027")
        #expect(back.to.first?.name == "Renée")
        #expect(back.from.first?.address == "thijs@datawijs.nl")
        #expect(back.plainText?.replacingOccurrences(of: "\r\n", with: "\n") == "Dank je!\n.punt aan het begin\n" + String(repeating: "lang ", count: 40))
        #expect(back.visibleAttachments.map(\.filename) == ["plan.txt"])
        #expect(back.headers["In-Reply-To"] == "<x1@klant.nl>")
        #expect(back.references == ["<x0@klant.nl>", "<x1@klant.nl>"])
        #expect(out.envelopeRecipients == ["renee@klant.nl", "archief@datawijs.nl"])
    }

    @Test func onderwerpen() {
        #expect(MessageBuilder.replySubject("RE: Antw: offerte") == "Re: offerte")
        #expect(MessageBuilder.replySubject("offerte") == "Re: offerte")
        #expect(MessageBuilder.forwardSubject("FW: offerte") == "Fwd: offerte")
    }

    @Test func dotStuffing() {
        let s = SMTPClient.dotStuff(Array("a\n.b\r\n..c\n".utf8))
        #expect(String(decoding: s, as: UTF8.self) == "a\r\n..b\r\n...c")
    }

    @Test func smtpTegenNepServer() async throws {
        let stream = ScriptedStream(greeting: "220 smtp.soverin.net ESMTP\r\n") { line in
            if line.hasPrefix("EHLO") { return "250-smtp.soverin.net\r\n250-AUTH PLAIN LOGIN\r\n250 8BITMIME\r\n" }
            if line.hasPrefix("AUTH PLAIN") { return "235 2.7.0 ok\r\n" }
            if line.hasPrefix("MAIL FROM") || line.hasPrefix("RCPT TO") { return "250 ok\r\n" }
            if line == "DATA" { return "354 ga je gang\r\n" }
            if line == "." { return "250 2.0.0 in de wachtrij\r\n" }
            if line == "QUIT" { return "221 doei\r\n" }
            return nil
        }
        try await SMTPClient.send(message: Array("Subject: x\r\n\r\nhoi\r\n".utf8), from: "thijs@datawijs.nl", recipients: ["a@b.nl"], endpoint: Endpoint(host: "smtp", port: 465), credentials: MailCredentials(username: "thijs@datawijs.nl", password: "pw"), connector: IMAPTests.FakeConnector(stream))
        #expect(stream.sent.contains("RCPT TO:<a@b.nl>"))
        #expect(stream.sent.contains("AUTH PLAIN " + Data("\0thijs@datawijs.nl\0pw".utf8).base64EncodedString()))
        #expect(stream.sent.contains("hoi"))
    }

    @Test func qpCoderingRondreis() {
        let tekst = "Ééntje = twee \t\nregel met spatie aan het eind \n" + String(repeating: "é", count: 60)
        let enc = MessageBuilder.encodeQuotedPrintable(tekst)
        #expect(enc.split(separator: "\r\n").allSatisfy { $0.count <= 76 })
        let dec = String(decoding: QuotedPrintable.decode(enc), as: UTF8.self)
        #expect(dec == tekst.replacingOccurrences(of: "\n", with: "\r\n"))
    }
}
