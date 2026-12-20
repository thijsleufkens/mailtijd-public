# Briefing voor UI-werk aan Mailtijd

Mailtijd is een native SwiftUI-app (iOS 26 + macOS 26, één codebase in `App/Shared`) voor
werkmail (IMAP/SMTP) en werkagenda (CalDAV) bij Soverin. Taal van de UI: **Nederlands**.
Ontwerp: modern iOS 26 / macOS 26 ("Liquid Glass"): gebruik standaard SwiftUI-componenten,
`.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))` voor zwevende kaarten,
SF Symbols, `.font(.headline)` enz. Geen eigen kleuren behalve agendakleuren en `Color.accentColor`.

## Je kunt NIET compileren

Er is hier geen Xcode. Schrijf daarom alleen API's waarvan je zeker bent dat ze bestaan in
SwiftUI voor iOS 17+/macOS 14+ (plus `.glassEffect`). Liever eenvoudig en correct dan slim.
Gebruik `#if os(iOS)` voor iOS-only modifiers zoals `.navigationBarTitleDisplayMode`,
`.textInputAutocapitalization`, `.keyboardType`.

## Lees eerst (niet wijzigen)

- `App/Shared/Model/AppModel.swift`: `AppModel` (via `@Environment(AppModel.self) private var app`),
  `app.account` (AccountSettings, schrijfbaar), `app.mail` (MailStore), `app.calendar` (CalendarStore).
- `App/Shared/Model/AccountSettings.swift`, `App/Shared/Model/Keychain.swift`
- `App/Shared/Model/CalendarStore.swift`: `occurrences`, `occurrences(on:)`, `calendars`,
  `visibleCalendars`, `calendar(_:)`, `load(around:force:)`, `create`, `update`, `delete(_:onlyThis:)`,
  `respond`, `isRecurring`, `defaultCalendarID`, `isLoading`, `lastError`, `CalendarStore.describe(_:)`.
- `App/Shared/Views/Components.swift`: `Avatar`, `Fmt.dayHeader/timeRange/relative/listDate`,
  `Color(hex:)`, `NextMeetingCard`, `ErrorBanner`.
- `Sources/MailtijdKit/ICal/ICalendar.swift`: `EventOccurrence` (`event`, `start`, `end`,
  `originalStart`, `calendarID`, `id`), `CalendarEvent` (`summary`, `location`, `notes`, `isAllDay`,
  `rrule`, `organizer`, `attendees`, `conferenceURL`, `timeZone`, `status`), `Attendee`.
- `Sources/MailtijdKit/ICal/ICalWriter.swift`: `EventDraft(summary:location:notes:start:end:isAllDay:timeZone:rrule:alarmMinutesBefore:)`.
- `Sources/MailtijdKit/CalDAV/CalDAVClient.swift`: `RemoteCalendar` (`id`, `name`, `colorHex`, `readOnly`).

## Regels

- Maak alleen de bestanden die in je opdracht staan. Wijzig niets anders. Geen git-commando's.
- Geen nieuwe types die al bestaan opnieuw definiëren.
- Async acties: `Task { do { try await ... } catch { foutmelding = CalendarStore.describe(error) } }`.
- Toegankelijkheid: `accessibilityLabel` op knoppen met alleen een icoon.
- Stop als de bestanden af zijn en meld in 5 regels wat je maakte.
