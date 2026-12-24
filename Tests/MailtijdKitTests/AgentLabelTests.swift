import Testing
@testable import MailtijdKit

@Suite("Agent-labels")
struct AgentLabelTests {
    @Test func categorieUitFlags() {
        #expect(AgentCategory.from(flags: ["\\Seen", "$MT_kennis"]) == .kennis)
        #expect(AgentCategory.from(flags: ["$mt_ACTIE"]) == .actie)
        #expect(AgentCategory.from(flags: ["\\Seen", "$MT_belangrijk"]) == nil)
        #expect(AgentCategory.from(flags: ["$MT_onzin"]) == nil)
    }

    @Test func belangrijk() {
        #expect(AgentCategory.isImportant(flags: ["$MT_actie", "$MT_belangrijk"]) == true)
        #expect(AgentCategory.isImportant(flags: ["$MT_reclame"]) == false)
        #expect(AgentCategory.isImportant(flags: ["\\Seen"]) == nil)
        #expect(AgentCategory.actie.keyword == "$MT_actie")
    }

    @Test func phishing() {
        #expect(AgentCategory.isPhishing(flags: ["$MT_reclame", "$MT_phishing"]))
        #expect(AgentCategory.isPhishing(flags: ["$mt_PHISHING"]))
        #expect(!AgentCategory.isPhishing(flags: ["$MT_reclame", "$MT_belangrijk"]))
        // Een vlag, geen categorie: hij verandert de categorie niet.
        #expect(AgentCategory.from(flags: ["$MT_phishing"]) == nil)
        #expect(AgentCategory.from(flags: ["$MT_phishing", "$MT_melding"]) == .melding)
    }

    @Test func koudeAcquisitie() {
        #expect(AgentCategory.isColdSales(flags: ["$MT_reclame", "$mt_KOUD"]))
        #expect(!AgentCategory.isColdSales(flags: ["$MT_reclame"]))
        #expect(!AgentCategory.isColdSales(flags: ["$MT_koud", "$MT_actie", "$MT_handmatig"]))
        #expect(!AgentCategory.isColdSales(flags: ["$MT_koud", "$MT_phishing"]))
        #expect(AgentCategory.from(flags: ["$MT_koud"]) == nil)
    }

    @Test func geboekt() {
        #expect(AgentCategory.isBooked(flags: ["$MT_admin", "$mt_GEBOEKT"]))
        #expect(!AgentCategory.isBooked(flags: ["$MT_admin"]))
        #expect(AgentCategory.bookedKeyword == "$MT_geboekt")
    }
}
