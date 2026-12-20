import Foundation

extension AccountSettings {
    /// Gmail (of Google Workspace via imap.gmail.com): andere servers en eigenaardigheden.
    var isGmail: Bool {
        imapHost.lowercased() == "imap.gmail.com"
    }

    static func isGmailAddress(_ email: String) -> Bool {
        let domain = email.lowercased().split(separator: "@").last.map(String.init) ?? ""
        return domain == "gmail.com" || domain == "googlemail.com"
    }

    /// Zet de Gmail-servers. De agenda (Google Calendar) gaat niet via een app-wachtwoord.
    mutating func useGmailServers() {
        imapHost = "imap.gmail.com"; imapPort = 993
        smtpHost = "smtp.gmail.com"; smtpPort = 465
        caldavURL = ""
    }
}
