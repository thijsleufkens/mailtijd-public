import Testing
@testable import MailtijdKit

@Suite("MIME-decodering")
struct MIMEDecodingTests {
    @Test func qpZachteAfbreking() {
        let s = "Dit is een la=\r\nnge regel en=\nnog een"
        #expect(String(decoding: QuotedPrintable.decode(s), as: UTF8.self) == "Dit is een lange regel ennog een")
    }

    @Test func qpHexBeideKasten() {
        #expect(QuotedPrintable.decode("Caf=C3=A9 caf=c3=a9") == Array("Café café".utf8))
    }

    @Test func qpOngeldigBlijftStaan() {
        #expect(String(decoding: QuotedPrintable.decode("a=ZZb="), as: UTF8.self) == "a=ZZb=")
    }

    @Test func qpHardeRegeleindeBlijft() {
        #expect(String(decoding: QuotedPrintable.decode("a\r\nb"), as: UTF8.self) == "a\r\nb")
    }

    @Test func base64MetRegeleindenEnZonderPadding() {
        // "Hallo wereld!" = SGFsbG8gd2VyZWxkIQ==
        #expect(Base64Lenient.decode("SGFsbG8g\r\nd2VyZWxk IQ") == Array("Hallo wereld!".utf8))
    }

    @Test func base64Leeg() {
        #expect(Base64Lenient.decode("").isEmpty)
    }

    @Test func charsetLatin1() {
        #expect(Charset.decode([0x63, 0x61, 0x66, 0xE9], charset: "ISO-8859-1") == "café")
    }

    @Test func charsetWindows1252EuroEnAanhalingstekens() {
        // 0x80 = €, 0x93/0x94 = “ ”
        #expect(Charset.decode([0x80, 0x20, 0x93, 0x78, 0x94], charset: "\"windows-1252\"") == "€ “x”")
    }

    @Test func charsetLatin9Euro() {
        // In iso-8859-15 is 0xA4 het euroteken, in latin1 is het ¤
        #expect(Charset.decode([0xA4], charset: "iso-8859-15") == "€")
        #expect(Charset.decode([0xA4], charset: "iso-8859-1") == "¤")
    }

    @Test func charsetKapotteUTF8ValtTerug() {
        #expect(Charset.decode([0x63, 0x61, 0x66, 0xE9], charset: "utf-8") == "café")
    }

    @Test func charsetOnbekendIsUTF8() {
        #expect(Charset.decode(Array("ëé".utf8), charset: "x-onbekend") == "ëé")
        #expect(Charset.decode(Array("ëé".utf8), charset: nil) == "ëé")
    }

    @Test func encodedWordQ() {
        #expect(EncodedWord.decode("=?UTF-8?Q?Caf=C3=A9_om_tien?=") == "Café om tien")
    }

    @Test func encodedWordBKleineLetters() {
        #expect(EncodedWord.decode("=?utf-8?b?SGFsbG8gd2VyZWxkIQ==?=") == "Hallo wereld!")
    }

    @Test func encodedWordAangrenzendWitruimteWeg() {
        #expect(EncodedWord.decode("=?UTF-8?Q?Goede?= \r\n =?UTF-8?Q?morgen?=") == "Goedemorgen")
    }

    @Test func encodedWordMetGewoneTekst() {
        #expect(EncodedWord.decode("Re: =?ISO-8859-1?Q?caf=E9?= vanavond") == "Re: café vanavond")
    }

    @Test func encodedWordTaalSuffix() {
        #expect(EncodedWord.decode("=?UTF-8*nl?Q?h=C3=A9?=") == "hé")
    }

    @Test func encodedWordKapotBlijftStaan() {
        #expect(EncodedWord.decode("=?UTF-8?X?abc?=") == "=?UTF-8?X?abc?=")
        #expect(EncodedWord.decode("gewoon onderwerp") == "gewoon onderwerp")
    }
}
