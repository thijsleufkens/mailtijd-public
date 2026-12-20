import Foundation

/// RRULE (RFC 5545 §3.3.10), het deel dat agenda's in de praktijk gebruiken:
/// FREQ DAILY/WEEKLY/MONTHLY/YEARLY, INTERVAL, COUNT, UNTIL, BYDAY (met rangnummer),
/// BYMONTHDAY, BYMONTH, BYSETPOS, WKST.
public struct RecurrenceRule: Sendable, Hashable {
    public enum Frequency: String, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }

    public struct WeekdayNum: Sendable, Hashable {
        /// 1 = zondag … 7 = zaterdag (Foundation-telling)
        public var weekday: Int
        /// nil = elke; 2 = tweede; -1 = laatste
        public var ordinal: Int?
    }

    public var frequency: Frequency
    public var interval: Int = 1
    public var count: Int?
    public var until: Date?
    public var byDay: [WeekdayNum] = []
    public var byMonthDay: [Int] = []
    public var byMonth: [Int] = []
    public var bySetPos: [Int] = []
    public var weekStart: Int = 2 // maandag
    public var raw: String

    static let dayCodes = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]

    public static func parse(_ s: String, timeZone: TimeZone, vtimezones: [ICalComponent] = []) -> RecurrenceRule? {
        var parts: [String: String] = [:]
        for kv in s.split(separator: ";") {
            let pair = kv.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { parts[pair[0].uppercased()] = String(pair[1]) }
        }
        guard let f = parts["FREQ"].flatMap({ Frequency(rawValue: $0.uppercased()) }) else { return nil }
        var r = RecurrenceRule(frequency: f, raw: s)
        r.interval = max(1, parts["INTERVAL"].flatMap(Int.init) ?? 1)
        r.count = parts["COUNT"].flatMap(Int.init)
        if let u = parts["UNTIL"] {
            let p = ICalProperty(name: "UNTIL", params: u.count == 8 ? ["VALUE": "DATE"] : [:], value: u)
            if let dt = ICalDateTime.parse(p, vtimezones: vtimezones, defaultZone: timeZone) {
                // Een UNTIL als datum geldt tot en met die dag
                r.until = dt.isDateOnly ? dt.date.addingTimeInterval(86399) : dt.date
            }
        }
        r.byDay = (parts["BYDAY"] ?? "").split(separator: ",").compactMap { token in
            let t = token.trimmingCharacters(in: .whitespaces).uppercased()
            guard t.count >= 2, let wd = dayCodes[String(t.suffix(2))] else { return nil }
            let num = t.dropLast(2)
            return WeekdayNum(weekday: wd, ordinal: num.isEmpty ? nil : Int(num))
        }
        r.byMonthDay = (parts["BYMONTHDAY"] ?? "").split(separator: ",").compactMap { Int($0) }
        r.byMonth = (parts["BYMONTH"] ?? "").split(separator: ",").compactMap { Int($0) }
        r.bySetPos = (parts["BYSETPOS"] ?? "").split(separator: ",").compactMap { Int($0) }
        if let w = parts["WKST"].flatMap({ dayCodes[$0.uppercased()] }) { r.weekStart = w }
        return r
    }

    /// Alle starttijden vanaf `start` (de DTSTART) die vóór `rangeEnd` beginnen.
    /// DTSTART telt altijd mee als eerste voorkomen (RFC 5545).
    public func occurrences(start: Date, timeZone: TimeZone, rangeEnd: Date, limit: Int = 50_000) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.firstWeekday = weekStart
        let time = cal.dateComponents([.hour, .minute, .second], from: start)
        let startDay = cal.dateComponents([.year, .month, .day, .weekday], from: start)

        var out: [Date] = [start]
        var produced = 1
        if let count, produced >= count { return out }

        func make(_ y: Int, _ m: Int, _ d: Int) -> Date? {
            var c = DateComponents(year: y, month: m, day: d, hour: time.hour, minute: time.minute, second: time.second)
            c.timeZone = timeZone
            guard let date = cal.date(from: c) else { return nil }
            // Ongeldige dag (31 februari) rolt door naar de volgende maand: overslaan
            let check = cal.dateComponents([.year, .month, .day], from: date)
            return (check.month == m && check.day == d) ? date : nil
        }

        func daysInMonth(_ y: Int, _ m: Int) -> Int {
            guard let first = cal.date(from: DateComponents(year: y, month: m, day: 1)),
                  let r = cal.range(of: .day, in: .month, for: first) else { return 30 }
            return r.count
        }

        func weekday(_ y: Int, _ m: Int, _ d: Int) -> Int {
            guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else { return 1 }
            return cal.component(.weekday, from: date)
        }

        /// Dagen in een maand volgens BYMONTHDAY/BYDAY, of de DTSTART-dag.
        func monthCandidates(_ y: Int, _ m: Int) -> [Int] {
            let dim = daysInMonth(y, m)
            var days: [Int]
            if !byMonthDay.isEmpty {
                days = byMonthDay.compactMap { $0 > 0 ? ($0 <= dim ? $0 : nil) : (dim + $0 + 1 >= 1 ? dim + $0 + 1 : nil) }
                if !byDay.isEmpty {
                    let wds = Set(byDay.map(\.weekday))
                    days = days.filter { wds.contains(weekday(y, m, $0)) }
                }
            } else if !byDay.isEmpty {
                days = []
                for bd in byDay {
                    let matching = (1...dim).filter { weekday(y, m, $0) == bd.weekday }
                    if let o = bd.ordinal {
                        let idx = o > 0 ? o - 1 : matching.count + o
                        if idx >= 0 && idx < matching.count { days.append(matching[idx]) }
                    } else {
                        days.append(contentsOf: matching)
                    }
                }
            } else {
                days = startDay.day! <= dim ? [startDay.day!] : []
            }
            return Array(Set(days)).sorted()
        }

        func applySetPos(_ dates: [Date]) -> [Date] {
            guard !bySetPos.isEmpty else { return dates }
            return bySetPos.compactMap { p in
                let idx = p > 0 ? p - 1 : dates.count + p
                return idx >= 0 && idx < dates.count ? dates[idx] : nil
            }.sorted()
        }

        var period = 0
        let maxPeriods = 100_000
        outer: while period < maxPeriods {
            var candidates: [Date] = []
            switch frequency {
            case .daily:
                guard let day = cal.date(byAdding: .day, value: period * interval, to: cal.startOfDay(for: start)), day < rangeEnd else { break outer }
                let c = cal.dateComponents([.year, .month, .day, .weekday], from: day)
                var ok = true
                if !byMonth.isEmpty && !byMonth.contains(c.month!) { ok = false }
                if !byMonthDay.isEmpty && !byMonthDay.contains(c.day!) { ok = false }
                if !byDay.isEmpty && !byDay.contains(where: { $0.weekday == c.weekday! }) { ok = false }
                if ok, let d = make(c.year!, c.month!, c.day!) { candidates = [d] }
            case .weekly:
                guard let weekStartDate = cal.dateInterval(of: .weekOfYear, for: start)?.start,
                      let thisWeek = cal.date(byAdding: .day, value: period * interval * 7, to: weekStartDate),
                      thisWeek < rangeEnd else { break outer }
                let wds = byDay.isEmpty ? [startDay.weekday!] : byDay.map(\.weekday)
                for offset in 0..<7 {
                    guard let day = cal.date(byAdding: .day, value: offset, to: thisWeek) else { continue }
                    let c = cal.dateComponents([.year, .month, .day, .weekday], from: day)
                    if wds.contains(c.weekday!), byMonth.isEmpty || byMonth.contains(c.month!), let d = make(c.year!, c.month!, c.day!) {
                        candidates.append(d)
                    }
                }
                candidates = applySetPos(candidates.sorted())
            case .monthly:
                let total = (startDay.year! * 12 + startDay.month! - 1) + period * interval
                let y = total / 12, m = total % 12 + 1
                if let first = cal.date(from: DateComponents(year: y, month: m, day: 1)), first >= rangeEnd { break outer }
                if byMonth.isEmpty || byMonth.contains(m) {
                    candidates = applySetPos(monthCandidates(y, m).compactMap { make(y, m, $0) })
                }
            case .yearly:
                let y = startDay.year! + period * interval
                if let first = cal.date(from: DateComponents(year: y, month: 1, day: 1)), first >= rangeEnd { break outer }
                let months = byMonth.isEmpty ? [startDay.month!] : byMonth.sorted()
                if byMonth.isEmpty && byDay.isEmpty && byMonthDay.isEmpty {
                    if let d = make(y, startDay.month!, startDay.day!) { candidates = [d] }
                } else {
                    for m in months { candidates += monthCandidates(y, m).compactMap { make(y, m, $0) } }
                    candidates = applySetPos(candidates.sorted())
                }
            }
            for d in candidates where d > start {
                if let until, d > until { break outer }
                if d >= rangeEnd { break outer }
                out.append(d)
                produced += 1
                if let count, produced >= count { break outer }
                if out.count >= limit { break outer }
            }
            // Vroeg stoppen als de periode al voorbij het venster ligt
            if let last = candidates.last, last >= rangeEnd { break }
            period += 1
        }
        return out
    }
}

public enum EventExpander {
    /// Zet masters + uitzonderingen om in voorkomens die het venster [from, to) raken.
    public static func expand(_ events: [CalendarEvent], calendarID: String, from: Date, to: Date) -> [EventOccurrence] {
        var masters: [String: CalendarEvent] = [:]
        var overrides: [String: [Date: CalendarEvent]] = [:]
        for e in events {
            if let rid = e.recurrenceID {
                overrides[e.uid, default: [:]][rid] = e
            } else {
                masters[e.uid] = e
            }
        }
        var out: [EventOccurrence] = []
        for (uid, master) in masters {
            let ovr = overrides[uid] ?? [:]
            var starts: [Date]
            if let rule = master.rrule {
                starts = rule.occurrences(start: master.start, timeZone: master.timeZone, rangeEnd: to)
            } else {
                starts = [master.start]
            }
            starts += master.rdates
            for s in Set(starts) where !master.exdates.contains(s) {
                if let o = ovr[s] {
                    if !o.isCancelled, o.start < to, o.end > from || o.start >= from {
                        out.append(EventOccurrence(event: o, start: o.start, end: o.end, originalStart: s, calendarID: calendarID))
                    }
                    continue
                }
                let e = s.addingTimeInterval(master.duration)
                let hits = (e > from && s < to) || (s >= from && s < to)
                if hits && !master.isCancelled {
                    out.append(EventOccurrence(event: master, start: s, end: e, originalStart: s, calendarID: calendarID))
                }
            }
            // Verplaatste uitzonderingen waarvan de oorspronkelijke datum buiten het venster valt
            for (rid, o) in ovr where !starts.contains(rid) && !o.isCancelled && o.end > from && o.start < to {
                out.append(EventOccurrence(event: o, start: o.start, end: o.end, originalStart: rid, calendarID: calendarID))
            }
        }
        // Losse uitzonderingen zonder master (uitnodiging voor één voorkomen)
        for (uid, ovr) in overrides where masters[uid] == nil {
            for (rid, o) in ovr where !o.isCancelled && o.end > from && o.start < to {
                out.append(EventOccurrence(event: o, start: o.start, end: o.end, originalStart: rid, calendarID: calendarID))
            }
        }
        return out.sorted { ($0.start, $0.event.summary) < ($1.start, $1.event.summary) }
    }
}
