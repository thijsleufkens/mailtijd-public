import Foundation

/// Labels die de mail-agent (op Strongbad) als IMAP-keyword op een bericht zet.
/// Ze staan op de server, zodat Mac, iPhone en andere mailprogramma's ze allemaal zien.
/// Afspraak met de agent: precies één categorie-keyword per bericht, plus eventueel
/// `$MT_belangrijk`, `$MT_phishing` en/of `$MT_koud`. Een bericht met een categorie is verwerkt; de agent kijkt er niet
/// opnieuw naar. De agent zet alleen labels: verplaatsen, verwijderen en versturen doet
/// Mailtijd pas na een klik van de gebruiker.
public enum AgentCategory: String, CaseIterable, Sendable, Codable {
    case actie, afspraak, klant, admin, kennis, melding, reclame

    public static let prefix = "$MT_"
    public static let importantKeyword = "$MT_belangrijk"
    /// Vlag naast de categorie: de agent vindt het bericht verdacht (phishing). Een vlag en
    /// geen categorie, zodat een al gelabeld bericht hem achteraf nog kan krijgen.
    public static let phishingKeyword = "$MT_phishing"
    /// Vlag naast de categorie: koude acquisitie van iemand die Thijs nooit mailde.
    public static let coldSalesKeyword = "$MT_koud"
    /// Gezet door de gebruiker (knop "Geboekt"): factuur/administratie is verwerkt.
    public static let bookedKeyword = "$MT_geboekt"
    /// Gezet als Thijs de categorie met de hand corrigeerde: de agent leert hiervan.
    public static let manualKeyword = "$MT_handmatig"
    /// Gezet door de agent op verzonden mail waarop na een paar werkdagen geen antwoord kwam.
    public static let waitingKeyword = "$MT_wacht"
    /// Gezet door Thijs ("Klaar" bij Wacht op antwoord): de agent zet `$MT_wacht` niet opnieuw.
    public static let waitingDoneKeyword = "$MT_wachtklaar"

    public var keyword: String { Self.prefix + rawValue }

    public var title: String {
        switch self {
        case .actie: return "Actie nodig"
        case .afspraak: return "Afspraken"
        case .klant: return "Klanten en netwerk"
        case .admin: return "Administratie"
        case .kennis: return "Nieuwsbrieven"
        case .melding: return "Meldingen"
        case .reclame: return "Reclame"
        }
    }

    /// Categorie uit de flags van een bericht (IMAP-keywords zijn hoofdletterongevoelig).
    public static func from(flags: Set<String>) -> AgentCategory? {
        for f in flags where f.count > prefix.count && f.lowercased().hasPrefix(prefix.lowercased()) {
            if let c = AgentCategory(rawValue: String(f.dropFirst(prefix.count)).lowercased()) { return c }
        }
        return nil
    }

    /// Of de agent het bericht belangrijk vond; nil als de agent het nog niet zag.
    public static func isImportant(flags: Set<String>) -> Bool? {
        guard from(flags: flags) != nil else { return nil }
        return flags.contains { $0.caseInsensitiveCompare(importantKeyword) == .orderedSame }
    }

    /// Of de agent het bericht als phishing/verdacht markeerde. Staat los van de categorie.
    public static func isBooked(flags: Set<String>) -> Bool {
        flags.contains { $0.caseInsensitiveCompare(bookedKeyword) == .orderedSame }
    }

    public static func isPhishing(flags: Set<String>) -> Bool {
        flags.contains { $0.caseInsensitiveCompare(phishingKeyword) == .orderedSame }
    }

    /// Of de agent het bericht als koude acquisitie markeerde. Phishing gaat voor, en een met de
    /// hand gekozen categorie heft de markering op.
    public static func isColdSales(flags: Set<String>) -> Bool {
        func has(_ keyword: String) -> Bool { flags.contains { $0.caseInsensitiveCompare(keyword) == .orderedSame } }
        return has(coldSalesKeyword) && !has(manualKeyword) && !has(phishingKeyword)
    }
}
