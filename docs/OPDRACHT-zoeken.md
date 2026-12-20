# Opdracht: zoekoperatoren

Implementeer `SearchQuery.parse`, `imapCriteria(calendar:)` en `matches(_:)` in
`Sources/MailtijdKit/Smart/SearchQuery.swift`. Doc-commentaren = specificatie,
`Tests/MailtijdKitTests/SearchQueryTests.swift` = acceptatie. `IMAPCommandPart` staat in
`Sources/MailtijdKit/IMAP/IMAPConnection.swift` (`.text(String)` en `.literal([UInt8])`).
Maandafkortingen voor IMAP: Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec (niet via DateFormatter/locale).
