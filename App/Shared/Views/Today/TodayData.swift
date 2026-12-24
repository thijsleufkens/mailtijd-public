import SwiftUI
import MailtijdKit

/// Wat er rechts (Mac) of na doorklikken (iPhone) bij Vandaag te zien is.
enum TodayFocus: Hashable {
    case message(account: String, id: String)
    case cleanup(String)
}

/// Een inbox-bericht met het account waar het in staat.
struct TodayItem: Identifiable {
    let account: String
    let message: MessageSummary
    var id: String { account + "|" + message.id }
    var category: AgentCategory? { AgentCategory.from(flags: message.flags) }
    /// De mail-agent vond dit bericht verdacht (`$MT_phishing`). Gaat vóór de categorie.
    var isPhishing: Bool { AgentCategory.isPhishing(flags: message.flags) }
}

/// Een plek waar een opruimgroep berichten heen kan sturen.
struct CleanupTarget: Identifiable {
    let id: String
    /// Korte naam, voor de keuze per bericht en de knop.
    let name: String
    /// De actie voor een account, of nil als dat account deze plek niet heeft.
    let action: (String) -> MailAction?
}

/// Eén groep onder Opruimen: welke berichten, en waarheen. Heeft een groep meer dan één
/// doel, dan kies je per bericht; het eerste doel is de standaard.
struct TodayCleanup: Identifiable {
    let id: String
    let title: String
    let icon: String
    let explanation: String
    let items: [TodayItem]
    let targets: [CleanupTarget]

    /// Voor de regel onder Opruimen, bijvoorbeeld "knowledge bank of Archief".
    var target: String { targets.map(\.name).joined(separator: " of ") }

    /// Doelen die voor dit bericht kunnen (het account moet de map hebben).
    func targets(for item: TodayItem) -> [CleanupTarget] {
        targets.filter { $0.action(item.account) != nil }
    }
}

extension AppModel {
    /// De inbox-berichten van alle accounts in dit profiel, nieuwste eerst.
    var todayInbox: [TodayItem] {
        profileAccounts.flatMap { a -> [TodayItem] in
            let s = store(a.id)
            return s.list(s.inbox?.path ?? "INBOX").map { TodayItem(account: a.id, message: $0) }
        }
        .sorted { $0.message.date > $1.message.date }
    }

    func isReturnedFromSnooze(_ item: TodayItem) -> Bool {
        item.message.messageID.map { store(item.account).returnedFromSnooze.contains($0) } ?? false
    }

    func todayMessage(account: String, id: String) -> MessageSummary? {
        let s = store(account)
        return s.list(s.inbox?.path ?? "INBOX").first { $0.id == id }
    }

    /// Map in een account waarvan het (leesbare) pad eindigt op `suffix`.
    func folder(_ account: String, endingWith suffix: String) -> String? {
        let s = store(account)
        return s.mailboxes.first { box in
            box.isSelectable && box.path != s.inbox?.path
                && ModifiedUTF7.decode(box.path).lowercased().hasSuffix(suffix.lowercased())
        }?.path
    }

    private static func isLinkedInInvite(_ m: MessageSummary) -> Bool {
        m.from.contains { $0.address.lowercased().contains("invitations@linkedin.com") }
    }

    /// Verdachte mail (phishing volgens de agent). Staat nooit in een opruimgroep naar
    /// Archief; de enige actie is Naar Ongewenst.
    var todayPhishing: [TodayItem] { todayInbox.filter(\.isPhishing) }

    /// Koude acquisitie volgens de agent, met als actie Naar Ongewenst. Een bericht met een vlag of
    /// net uit snooze staat al elders; zonder map Ongewenst blijft het gewone reclame.
    var todayColdSales: [TodayItem] { todayInbox.filter(isColdSales) }

    func isColdSales(_ item: TodayItem) -> Bool {
        AgentCategory.isColdSales(flags: item.message.flags) && !item.message.isFlagged
            && !isReturnedFromSnooze(item) && store(item.account).mailbox(.junk) != nil
    }

    /// Groepen die je in één keer kunt wegzetten. Gemarkeerde berichten, wat net uit
    /// snooze kwam en verdachte mail blijven altijd staan.
    var todayCleanups: [TodayCleanup] {
        let kandidaten = todayInbox.filter { !$0.message.isFlagged && !isReturnedFromSnooze($0) && !$0.isPhishing && !isColdSales($0) }
        var out: [TodayCleanup] = []

        let linkedin = kandidaten.filter {
            Self.isLinkedInInvite($0.message) && folder($0.account, endingWith: "LinkedIn Invites accepted") != nil
        }
        if !linkedin.isEmpty {
            out.append(TodayCleanup(
                id: "linkedin", title: "LinkedIn-uitnodigingen", icon: "person.badge.plus",
                explanation: "Meldingen dat iemand je uitnodiging accepteerde of je wil toevoegen.",
                items: linkedin,
                targets: [CleanupTarget(id: "linkedin", name: "LinkedIn Invites accepted") { [unowned self] account in
                    self.folder(account, endingWith: "LinkedIn Invites accepted").map { .move($0) }
                }]))
        }
        let rest = kandidaten.filter { !Self.isLinkedInInvite($0.message) }

        let kennis = rest.filter { $0.category == .kennis }
        if !kennis.isEmpty {
            var doelen: [CleanupTarget] = []
            if kennis.contains(where: { folder($0.account, endingWith: "knowledge bank") != nil }) {
                doelen.append(CleanupTarget(id: "kennis", name: "knowledge bank") { [unowned self] account in
                    self.folder(account, endingWith: "knowledge bank").map { .move($0) }
                })
            }
            doelen.append(CleanupTarget(id: "archief", name: "Archief") { _ in .archive })
            out.append(TodayCleanup(
                id: "kennis", title: "Nieuwsbrieven", icon: "books.vertical",
                explanation: "Kies per bericht: bewaren in de knowledge bank of weg naar Archief. Vink uit wat je eerst nog wilt lezen.",
                items: kennis, targets: doelen))
        }

        // Facturen: weg uit de inbox, blijven vindbaar onder Administratie (label blijft).
        // Wat nog actie vraagt (te betalen) heeft categorie actie en staat hier dus niet.
        let admin = rest.filter { $0.category == .admin }
        if !admin.isEmpty {
            out.append(TodayCleanup(
                id: "admin", title: "Facturen en administratie", icon: "doc.text",
                explanation: "Facturen, bonnen en bevestigingen. Ze gaan naar Archief en staan klaar onder Administratie tot je ze als geboekt markeert.",
                items: admin,
                targets: [CleanupTarget(id: "archief", name: "Archief") { _ in .archive }]))
        }

        let ruis = rest.filter { $0.category == .melding || $0.category == .reclame }
        if !ruis.isEmpty {
            out.append(TodayCleanup(
                id: "ruis", title: "Meldingen en reclame", icon: "bell.slash",
                explanation: "Automatische meldingen, bevestigingen en reclame. Ze blijven in Archief te vinden.",
                items: ruis,
                targets: [CleanupTarget(id: "archief", name: "Archief") { _ in .archive }]))
        }
        return out
    }
}

/// Opruimen bekijken vóór het verplaatsen: alle berichten staan aangevinkt; vink uit wat
/// moet blijven, en kies per bericht het doel als de groep er meer heeft. Pas de knop
/// onderaan verplaatst, en dat is via de balk ongedaan te maken.
struct TodayCleanupReview: View {
    @Environment(AppModel.self) private var app
    let cleanupID: String
    var onDone: () -> Void = {}
    /// Uitgevinkt (blijft in de inbox).
    @State private var excluded: Set<String> = []
    /// Gekozen doel per bericht, als het afwijkt van het eerste doel dat kan.
    @State private var choice: [String: String] = [:]

    private var cleanup: TodayCleanup? { app.todayCleanups.first { $0.id == cleanupID } }

    var body: some View {
        if let c = cleanup {
            let chosen = c.items.filter { !excluded.contains($0.id) }
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(c.title, systemImage: c.icon)
                        .font(.title2.weight(.semibold))
                    Text(c.explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("\(chosen.count) van \(c.items.count) aangevinkt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(excluded.isEmpty ? "Niets aanvinken" : "Alles aanvinken") {
                            excluded = excluded.isEmpty ? Set(c.items.map(\.id)) : []
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                List(c.items) { item in
                    reviewRow(c, item, on: !excluded.contains(item.id))
                }
                .listStyle(.plain)

                Divider()

                HStack {
                    Text("Ongedaan maken kan daarna met de balk onderin.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(knopTekst(c, chosen)) {
                        uitvoeren(c, chosen)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty)
                }
                .padding()
            }
            .task(id: cleanupID) { await laadAfmelden() }
        } else {
            ContentUnavailableView("Niets meer op te ruimen", systemImage: "checkmark.circle")
        }
    }

    /// Afmeldheaders bijhalen voor berichten uit een oudere cache.
    private func laadAfmelden() async {
        guard let c = cleanup else { return }
        for (account, items) in Dictionary(grouping: c.items, by: \.account) {
            await app.store(account).loadUnsubscribeHeaders(items.map(\.message))
        }
    }

    /// Het doel van een bericht: de eigen keuze, anders het eerste doel dat kan.
    private func doel(_ c: TodayCleanup, _ item: TodayItem) -> CleanupTarget? {
        let mogelijk = c.targets(for: item)
        return mogelijk.first { $0.id == choice[item.id] } ?? mogelijk.first
    }

    private func knopTekst(_ c: TodayCleanup, _ chosen: [TodayItem]) -> String {
        if c.targets.count == 1 { return "Verplaats \(chosen.count) naar \(c.target)" }
        let telling = c.targets.compactMap { t -> String? in
            let n = chosen.filter { doel(c, $0)?.id == t.id }.count
            return n == 0 ? nil : "\(n) naar \(t.name)"
        }
        return telling.isEmpty ? "Verwerk" : "Verwerk: " + telling.joined(separator: ", ")
    }

    private func reviewRow(_ c: TodayCleanup, _ item: TodayItem, on: Bool) -> some View {
        let mogelijk = c.targets(for: item)
        return HStack(spacing: 8) {
            rowToggle(item, on: on)
            // Afgemeld? Dan hoeft hij niet bewaard: zet hem op Archief en aangevinkt.
            UnsubscribeButton(store: app.store(item.account), message: item.message, compact: true) {
                if let archief = mogelijk.first(where: { $0.id == "archief" }) { choice[item.id] = archief.id }
                excluded.remove(item.id)
            }
            .frame(width: 22)
            if c.targets.count > 1 {
                Picker("Doel", selection: Binding(
                    get: { doel(c, item)?.id ?? "" },
                    set: { choice[item.id] = $0; excluded.remove(item.id) }
                )) {
                    ForEach(mogelijk) { t in Text(t.name).tag(t.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(mogelijk.count < 2)
                .opacity(on ? 1 : 0.4)
            }
        }
    }

    private func rowToggle(_ item: TodayItem, on: Bool) -> some View {
        let m = item.message
        return Button {
            if on { excluded.insert(item.id) } else { excluded.remove(item.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.from.first?.displayName ?? "(onbekend)")
                        .font(.subheadline.weight(m.isSeen ? .regular : .semibold))
                        .lineLimit(1)
                    Text(m.subject.isEmpty ? "(geen onderwerp)" : m.subject)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Fmt.listDate(m.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .opacity(on ? 1 : 0.55)
        }
        .buttonStyle(.plain)
    }

    private func uitvoeren(_ c: TodayCleanup, _ chosen: [TodayItem]) {
        // Per account en doel één opdracht, zodat ongedaan maken per groep werkt.
        let groepen = Dictionary(grouping: chosen) { item in
            item.account + "|" + (doel(c, item)?.id ?? "")
        }
        // Nu al vastleggen: de keuzes worden hieronder gewist, vóór de Task draait.
        let opdrachten: [(String, MailAction, [MessageSummary])] = groepen.values.compactMap { items in
            guard let eerste = items.first, let actie = doel(c, eerste)?.action(eerste.account) else { return nil }
            return (eerste.account, actie, items.map(\.message))
        }
        Task {
            for (account, actie, berichten) in opdrachten {
                await app.store(account).apply(actie, to: berichten)
            }
        }
        excluded = []
        choice = [:]
        onDone()
    }
}
