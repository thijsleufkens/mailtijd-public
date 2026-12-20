import Foundation
import Testing
@testable import MailtijdKit

@Suite("Afmelden")
struct UnsubscribeTests {
    @Test func eenKlikAlsPostErbijStaat() {
        let u = Unsubscribe.parse(
            listUnsubscribe: "<mailto:uit@lijst.nl?subject=stop>, <https://lijst.nl/uit?a=1,2>",
            listUnsubscribePost: "List-Unsubscribe=One-Click")
        #expect(u == .oneClick(URL(string: "https://lijst.nl/uit?a=1,2")!))
        #expect(u?.isAutomatic == true)
    }

    @Test func zonderPostLieverMailDanWebpagina() {
        let u = Unsubscribe.parse(
            listUnsubscribe: "<https://lijst.nl/uit>, <mailto:uit@lijst.nl?subject=stop%20maar>",
            listUnsubscribePost: nil)
        #expect(u == .mailto(address: "uit@lijst.nl", subject: "stop maar", body: "unsubscribe"))
    }

    @Test func alleenWebpagina() {
        let u = Unsubscribe.parse(listUnsubscribe: "<https://lijst.nl/uit>", listUnsubscribePost: nil)
        #expect(u == .web(URL(string: "https://lijst.nl/uit")!))
        #expect(u?.isAutomatic == false)
    }

    @Test func httpTeltNietEnOnzinGeeftNil() {
        #expect(Unsubscribe.parse(listUnsubscribe: "<http://lijst.nl/uit>", listUnsubscribePost: "List-Unsubscribe=One-Click") == nil)
        #expect(Unsubscribe.parse(listUnsubscribe: "<mailto:a@b.nl,c@d.nl>", listUnsubscribePost: nil) == nil)
        #expect(Unsubscribe.parse(listUnsubscribe: nil, listUnsubscribePost: nil) == nil)
    }

    @Test func mailZonderOnderwerpKrijgtUnsubscribe() {
        #expect(Unsubscribe.parse(listUnsubscribe: "<mailto:leave-123@mail.nl>", listUnsubscribePost: nil)
                == .mailto(address: "leave-123@mail.nl", subject: "unsubscribe", body: "unsubscribe"))
    }

    @Test func eenKlikVerzoek() {
        let r = Unsubscribe.oneClickRequest(URL(string: "https://lijst.nl/uit")!)
        #expect(r.httpMethod == "POST")
        #expect(r.httpBody == Data("List-Unsubscribe=One-Click".utf8))
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    }
}
