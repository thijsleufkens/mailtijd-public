import Foundation
import UserNotifications
import MailtijdKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Lokale meldingen. Er is geen pushserver: niets van je mail verlaat het apparaat.
enum Notifier {
    private static let seenKey = "mailtijd.gemeld"
    /// Ongelezen per account; het badge-getal is de som.
    private static var unreadCounts: [String: Int] = [:]

    static func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        center.delegate = MeetingNotificationDelegate.shared
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// Meldt ongelezen berichten die nog niet gemeld zijn, en zet het badge-getal.
    static func newMail(in list: [MessageSummary], account: String, enabled: Bool) async {
        let center = UNUserNotificationCenter.current()
        let unread = list.filter { !$0.isSeen }
        unreadCounts[account] = unread.count
        try? await center.setBadgeCount(unreadCounts.values.reduce(0, +))
        guard enabled else { return }
        // Elk account heeft een INBOX met eigen nummers; het eerste houdt de oude sleutels.
        func key(_ m: MessageSummary) -> String { account == AccountSettings.firstID ? m.id : "\(account)|\(m.id)" }
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        let fresh = unread.filter { !seen.contains(key($0)) && $0.date > Date().addingTimeInterval(-6 * 3600) }
        for m in fresh.prefix(5) {
            let content = UNMutableNotificationContent()
            content.title = m.from.first?.displayName ?? "Nieuwe mail"
            content.subtitle = m.subject
            content.body = PreviewText.clean(m.preview ?? "")
            content.sound = .default
            content.threadIdentifier = "mail"
            content.userInfo = ["mailbox": m.mailbox, "uid": Int(m.uid)]
            try? await center.add(UNNotificationRequest(identifier: key(m), content: content, trigger: nil))
        }
        let old = seen.subtracting(unread.map(key))
        seen = Set(unread.map(key)).union(old.prefix(2000)) // wat nu ongelezen is nooit vergeten
        UserDefaults.standard.set(Array(seen), forKey: seenKey)
    }

    /// Account weggehaald: telt niet meer mee in het badge-getal.
    static func forget(account: String) async {
        unreadCounts[account] = nil
        try? await UNUserNotificationCenter.current().setBadgeCount(unreadCounts.values.reduce(0, +))
    }

    /// Herinneringen voor afspraken in de komende 2 dagen (10 minuten vooraf).
    static func scheduleReminders(for occurrences: [EventOccurrence]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("afspraak-") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let now = Date()
        let f = DateFormatter()
        f.timeStyle = .short
        for o in occurrences where !o.event.isAllDay && o.start > now.addingTimeInterval(10 * 60) && o.start < now.addingTimeInterval(2 * 86400) {
            let content = UNMutableNotificationContent()
            content.title = o.event.summary
            content.body = [f.string(from: o.start), o.event.location].compactMap { $0 }.joined(separator: " · ")
            content.sound = .default
            content.threadIdentifier = "agenda"
            let fire = o.start.addingTimeInterval(-10 * 60)
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "afspraak-" + o.id, content: content, trigger: trigger))
        }
    }

    /// Start-melding voor online afspraken in de komende 24 uur: 1 minuut voor de
    /// start, met de vergaderlink in userInfo. Tikken opent de link (zie de delegate).
    /// Oude mt-meeting/-meldingen worden eerst weggehaald, dus herplannen is veilig.
    static func scheduleMeetingAlerts(for occurrences: [EventOccurrence]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("mt-meeting-") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let now = Date()
        for o in occurrences where !o.event.isAllDay && !o.event.isCancelled
            && o.start > now.addingTimeInterval(60) && o.start < now.addingTimeInterval(24 * 3600) {
            guard let link = o.event.meetingLink else { continue }
            let content = UNMutableNotificationContent()
            content.title = o.event.summary
            content.body = "Begint over 1 minuut"
            content.sound = .default
            content.threadIdentifier = "agenda"
            content.userInfo = ["meetingURL": link.url.absoluteString]
            let fire = o.start.addingTimeInterval(-60)
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "mt-meeting-" + o.id, content: content, trigger: trigger))
        }
    }
}

/// Opent de vergaderlink als je op een start-melding tikt.
private final class MeetingNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MeetingNotificationDelegate()

    /// Ook tonen als Mailtijd vooraan staat (anders slikt het systeem de melding in).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let s = response.notification.request.content.userInfo["meetingURL"] as? String,
           let url = URL(string: s) {
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
        }
        completionHandler()
    }
}
