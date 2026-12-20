import Foundation

/// Resultaat van een zin als "lunch met Jan morgen 12:30 in Venlo".
public struct QuickAddResult: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var location: String?

    public init(title: String, start: Date, end: Date, isAllDay: Bool, location: String?) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
    }
}

public enum QuickAdd {
    /// Snel een afspraak invoeren in het Nederlands. Alles hoofdletterongevoelig; `calendar` bepaalt
    /// de tijdzone (gebruik `calendar.timeZone` voor alle berekeningen).
    ///
    /// **Datum** (één van, standaard vandaag):
    /// - `vandaag`, `morgen`, `overmorgen`
    /// - weekdag `maandag`…`zondag` of `ma di wo do vr za zo` → eerstvolgende die dag, vandaag telt
    ///   NIET mee (op zaterdag betekent "zaterdag" over 7 dagen); met `volgende week` ervoor: de die
    ///   dag in de week (ma–zo) na de huidige week
    /// - `12 jan`, `12 januari`, `3 feb.` (maandnamen Nederlands, voluit of 3 letters, optioneel punt),
    ///   optioneel met jaar `12 januari 2028`; zonder jaar: dit jaar, of volgend jaar als de datum al voorbij is
    /// - `12-1`, `12/1` (dag-maand), `2027-01-12`
    ///
    /// **Tijd** (zonder tijd → hele dag):
    /// - `14:00`, `14.30`, `om 9`, `9u`, `14 uur`, `9:05u`
    /// - `half 3` / `half drie` = 2:30; `kwart over 2` = 2:15; `kwart voor 3` = 2:45
    ///   (getallen als woord: een…twaalf)
    /// - een losse uurwaarde 1–7 zonder "ochtends"/"s ochtends" betekent middag (+12); `'s ochtends`
    ///   of `ochtend` voorkomt dat; `'s avonds`/`avond` telt +12 bij uren < 12
    /// - bereik `9-10`, `9:30-11`, `van 9 tot 10:30`, `14:00 - 15:30`
    ///
    /// **Duur** (alleen zonder bereik; standaard 1 uur): `1u`/`1 uur`, `2 uur`, `30 min`, `45 minuten`,
    /// `anderhalf uur` (90 min), `1,5 uur`, `kwartier` (15 min), `half uur` (30 min).
    /// Staat er al een tijd, dan is een volgende `N uur` een duur (`15:00 2 uur` = 2 uur lang).
    /// Hele dag zonder duur: eind = start + 1 dag. Hele dag met `3 dagen`: eind = start + 3 dagen.
    ///
    /// **Locatie**: alles na het laatste losse woord `in`, `bij` of `@` aan het eind van de zin, mits
    /// daar géén datum/tijd meer in staat (dan blijft het in de titel).
    ///
    /// **Titel**: de overgebleven woorden, met de originele hoofdletters, witruimte samengevoegd,
    /// losse verbindingswoorden aan begin/eind (`om`, `op`, `van`, `tot`, `,`) weg. Eerste letter hoofdletter.
    ///
    /// Lege titel na parsen → nil. Ongeldige datum (31 februari) → nil.
    public static func parse(_ text: String, now: Date, calendar: Calendar) -> QuickAddResult? {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        guard !tokens.isEmpty else { return nil }
        let n = tokens.count

        func low(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        }
        func norm(_ s: String) -> String {
            var t = low(s)
            if t.hasSuffix(".") { t.removeLast() }
            return t
        }
        func digits(_ s: String) -> Int? {
            guard !s.isEmpty, s.allSatisfy({ $0.isNumber }) else { return nil }
            return Int(s)
        }

        let numberWords: [String: Int] = [
            "een": 1, "twee": 2, "drie": 3, "vier": 4, "vijf": 5, "zes": 6,
            "zeven": 7, "acht": 8, "negen": 9, "tien": 10, "elf": 11, "twaalf": 12,
        ]
        let monthNames: [String: Int] = [
            "januari": 1, "jan": 1, "februari": 2, "feb": 2, "maart": 3, "mrt": 3, "maa": 3,
            "april": 4, "apr": 4, "mei": 5, "juni": 6, "jun": 6, "juli": 7, "jul": 7,
            "augustus": 8, "aug": 8, "september": 9, "sep": 9, "oktober": 10, "okt": 10,
            "november": 11, "nov": 11, "december": 12, "dec": 12,
        ]
        // (weekdag volgens de kalender (1 = zondag), index in de week (maandag = 0))
        let weekdayNames: [String: (Int, Int)] = [
            "maandag": (2, 0), "ma": (2, 0), "dinsdag": (3, 1), "di": (3, 1),
            "woensdag": (4, 2), "wo": (4, 2), "donderdag": (5, 3), "do": (5, 3),
            "vrijdag": (6, 4), "vr": (6, 4), "zaterdag": (7, 5), "za": (7, 5),
            "zondag": (1, 6), "zo": (1, 6),
        ]

        let nowComps = calendar.dateComponents([.year, .month, .day, .weekday], from: now)
        guard let year0 = nowComps.year, let month0 = nowComps.month, let day0 = nowComps.day,
              let weekdayNow = nowComps.weekday,
              let today = calendar.date(from: DateComponents(year: year0, month: month0, day: day0, hour: 0, minute: 0))
        else { return nil }

        func makeDate(year: Int, month: Int, day: Int) -> Date? {
            guard let d = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 0, minute: 0)) else { return nil }
            let back = calendar.dateComponents([.year, .month, .day], from: d)
            guard back.year == year, back.month == month, back.day == day else { return nil }
            return d
        }
        func addDays(_ days: Int, to date: Date) -> Date? {
            calendar.date(byAdding: .day, value: days, to: date)
        }
        // Zonder jaar: dit jaar, of volgend jaar als de datum al voorbij is (of niet bestaat).
        func resolveDate(day: Int, month: Int, year: Int?) -> Date? {
            if let year = year { return makeDate(year: year, month: month, day: day) }
            for offset in 0...1 {
                guard let d = makeDate(year: year0 + offset, month: month, day: day) else { continue }
                if offset == 0 && d < today { continue }
                return d
            }
            return nil
        }
        // Eerstvolgende die weekdag; vandaag telt niet mee.
        func nextWeekday(_ target: Int) -> Date? {
            var ahead = (target - weekdayNow + 7) % 7
            if ahead == 0 { ahead = 7 }
            return addDays(ahead, to: today)
        }
        // Die weekdag in de week (ma–zo) na de huidige week.
        func nextWeekDay(at index: Int) -> Date? {
            let sinceMonday = weekdayNow == 1 ? 6 : weekdayNow - 2
            guard let monday = addDays(-sinceMonday, to: today),
                  let nextMonday = addDays(7, to: monday)
            else { return nil }
            return addDays(index, to: nextMonday)
        }

        /// (uur, minuut, heeft ':' of '.', heeft suffix 'u')
        func splitTime(_ t: String) -> (Int, Int, Bool, Bool)? {
            var s = t
            var hadU = false
            if s.count > 1 && s.hasSuffix("u") { s.removeLast(); hadU = true }
            if let idx = s.firstIndex(of: ":") ?? s.firstIndex(of: ".") {
                let hp = s[..<idx]
                let mp = s[s.index(after: idx)...]
                guard !hp.isEmpty, !mp.isEmpty,
                      hp.allSatisfy({ $0.isNumber }), mp.allSatisfy({ $0.isNumber }),
                      let h = Int(hp), let m = Int(mp),
                      (0...23).contains(h), (0...59).contains(m)
                else { return nil }
                return (h, m, true, hadU)
            }
            guard s.allSatisfy({ $0.isNumber }), let h = Int(s), (0...23).contains(h) else { return nil }
            return (h, 0, false, hadU)
        }
        /// (uur, minuut, losUur, aantal tokens); `allowBare` staat een kaal getal toe (na "om" of in een bereik)
        func matchTime(at i: Int, allowBare: Bool) -> (Int, Int, Bool, Int)? {
            guard i >= 0 && i < n, let st = splitTime(low(tokens[i])) else { return nil }
            if st.2 { return (st.0, st.1, false, 1) }          // 14:00 / 14.30 / 9:05u
            if st.3 { return (st.0, 0, true, 1) }               // 9u
            if i + 1 < n {
                let w2 = norm(tokens[i + 1])
                if w2 == "uur" || w2 == "u" { return (st.0, 0, true, 2) }  // 14 uur
                if allowBare && monthNames[w2] != nil { return nil }        // "12 januari" is een datum
            }
            if allowBare { return (st.0, 0, true, 1) }
            return nil
        }
        func parseISODate(_ t: String) -> (Int, Int, Int)? {
            let parts = t.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, parts[1].count <= 2, parts[2].count <= 2,
                  let y = digits(String(parts[0])), let m = digits(String(parts[1])), let d = digits(String(parts[2])),
                  (1...12).contains(m), (1...31).contains(d)
            else { return nil }
            return (y, m, d)
        }
        func parseNumericDate(_ t: String) -> (Int, Int)? {
            let sep: Character
            if t.firstIndex(of: "-") != nil { sep = "-" }
            else if t.firstIndex(of: "/") != nil { sep = "/" }
            else { return nil }
            let parts = t.split(separator: sep, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].count <= 2, parts[1].count <= 2,
                  let d = digits(String(parts[0])), let m = digits(String(parts[1])),
                  (1...31).contains(d), (1...12).contains(m)
            else { return nil }
            return (d, m)
        }
        /// "9-12" of "9:30-11" als bereik; alleen als het einde na het begin ligt.
        func parseAttachedRange(_ t: String) -> ((Int, Int), (Int, Int))? {
            guard let dash = t.firstIndex(of: "-") else { return nil }
            let left = String(t[..<dash])
            let right = String(t[t.index(after: dash)...])
            guard !left.isEmpty, !right.isEmpty, right.firstIndex(of: "-") == nil,
                  let a = splitTime(low(left)), let b = splitTime(low(right)),
                  b.0 > a.0 || (b.0 == a.0 && b.1 > a.1)
            else { return nil }
            return ((a.0, a.1), (b.0, b.1))
        }
        func parseCommaHours(_ t: String) -> Double? {
            let parts = t.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, parts[0].count <= 2,
                  parts[0].allSatisfy({ $0.isNumber }), parts[1].allSatisfy({ $0.isNumber })
            else { return nil }
            return Double(String(parts[0]) + "." + String(parts[1]))
        }
        func smallNumber(_ rawToken: String) -> Int? {
            if let v = digits(rawToken), (1...12).contains(v) { return v }
            return numberWords[norm(rawToken)]
        }
        func rangeOK(_ a: (Int, Int, Bool, Int), _ b: (Int, Int, Bool, Int)) -> Bool {
            b.0 > a.0 || (b.0 == a.0 && b.1 > a.1)
        }

        var consumed = [Bool](repeating: false, count: n)
        var dateDay: Date?
        var startTime: (Int, Int, Bool)?
        var rangeEnd: (Int, Int)?
        var hasRange = false
        var durationMinutes: Int?
        var durationDays: Int?
        var morning = false
        var evening = false

        var i = 0
        while i < n {
            if consumed[i] { i += 1; continue }
            let raw = tokens[i]
            let w = norm(raw)
            var matched = false
            var advance = 1

            // dagdeel: 's ochtends / 's avonds / ochtend / avond
            if w == "'s" && i + 1 < n {
                let w2 = norm(tokens[i + 1])
                if w2 == "ochtends" { morning = true; matched = true; advance = 2 }
                else if w2 == "avonds" { evening = true; matched = true; advance = 2 }
            }
            if !matched && (w == "ochtends" || w == "ochtend") { morning = true; matched = true }
            if !matched && (w == "avonds" || w == "avond") { evening = true; matched = true }

            // volgende week <weekdag>
            if !matched && dateDay == nil && w == "volgende" && i + 2 < n && norm(tokens[i + 1]) == "week",
               let info = weekdayNames[norm(tokens[i + 2])], let d = nextWeekDay(at: info.1) {
                dateDay = d
                matched = true
                advance = 3
            }

            // vandaag / morgen / overmorgen
            if !matched && dateDay == nil {
                if w == "vandaag" { dateDay = today; matched = true }
                else if w == "morgen" { dateDay = addDays(1, to: today); matched = true }
                else if w == "overmorgen" { dateDay = addDays(2, to: today); matched = true }
            }

            // weekdag (maandag…zondag / ma di wo do vr za zo)
            if !matched && dateDay == nil, let info = weekdayNames[w], let d = nextWeekday(info.0) {
                dateDay = d
                matched = true
            }

            // <dag> <maand> [<jaar>]
            if !matched && dateDay == nil, let day = digits(raw), (1...31).contains(day), i + 1 < n,
               let month = monthNames[norm(tokens[i + 1])] {
                var year: Int?
                var count = 2
                if i + 2 < n, tokens[i + 2].count == 4, let y = digits(tokens[i + 2]) {
                    year = y
                    count = 3
                }
                guard let d = resolveDate(day: day, month: month, year: year) else { return nil }
                dateDay = d
                matched = true
                advance = count
            }

            // datum of bereik in één token: 2027-04-01, 9-12, 12-1, 5/3
            if !matched && dateDay == nil, let iso = parseISODate(raw) {
                guard let d = makeDate(year: iso.0, month: iso.1, day: iso.2) else { return nil }
                dateDay = d
                matched = true
            }
            if !matched && startTime == nil && !hasRange, let r = parseAttachedRange(low(raw)) {
                startTime = (r.0.0, r.0.1, false)
                rangeEnd = r.1
                hasRange = true
                matched = true
            }
            if !matched && dateDay == nil, let nd = parseNumericDate(raw) {
                guard let d = resolveDate(day: nd.0, month: nd.1, year: nil) else { return nil }
                dateDay = d
                matched = true
            }

            // bereiken over meerdere tokens: van 9 tot 10:30 / 14:00 - 15:30
            if !matched && startTime == nil && !hasRange {
                if w == "van", let t1 = matchTime(at: i + 1, allowBare: true) {
                    let j = i + 1 + t1.3
                    if j < n && norm(tokens[j]) == "tot", let t2 = matchTime(at: j + 1, allowBare: true),
                       rangeOK(t1, t2) {
                        startTime = (t1.0, t1.1, t1.2)
                        rangeEnd = (t2.0, t2.1)
                        hasRange = true
                        matched = true
                        advance = 1 + t1.3 + 1 + t2.3
                    }
                } else if let t1 = matchTime(at: i, allowBare: true) {
                    let j = i + t1.3
                    if j < n && tokens[j] == "-", let t2 = matchTime(at: j + 1, allowBare: true),
                       rangeOK(t1, t2) {
                        startTime = (t1.0, t1.1, t1.2)
                        rangeEnd = (t2.0, t2.1)
                        hasRange = true
                        matched = true
                        advance = t1.3 + 1 + t2.3
                    }
                }
            }

            // half 3 / half drie (= 2:30) / half uur (= 30 min); kwart over 2 / kwart voor 3
            if !matched && w == "half" && i + 1 < n {
                let w2 = norm(tokens[i + 1])
                if w2 == "uur" || w2 == "u" {
                    if !hasRange { durationMinutes = 30; matched = true; advance = 2 }
                } else if let num = smallNumber(tokens[i + 1]), startTime == nil && !hasRange {
                    startTime = (num - 1, 30, true)
                    matched = true
                    advance = 2
                }
            }
            if !matched && w == "kwart" && i + 2 < n {
                let w2 = norm(tokens[i + 1])
                if (w2 == "over" || w2 == "voor"), let num = smallNumber(tokens[i + 2]),
                   startTime == nil && !hasRange {
                    if w2 == "over" { startTime = (num, 15, true) }
                    else { startTime = (num - 1, 45, true) }
                    matched = true
                    advance = 3
                }
            }

            // om 9 / om 8:45
            if !matched && w == "om" && startTime == nil && !hasRange,
               let t = matchTime(at: i + 1, allowBare: true) {
                startTime = (t.0, t.1, t.2)
                matched = true
                advance = 1 + t.3
            }

            // losse tijd: 14:00 / 14.30 / 9u / 14 uur
            if !matched && startTime == nil && !hasRange,
               let t = matchTime(at: i, allowBare: false) {
                startTime = (t.0, t.1, t.2)
                matched = true
                advance = t.3
            }

            // duur (alleen zonder bereik)
            if !matched && !hasRange {
                if let num = digits(raw), i + 1 < n {
                    let w2 = norm(tokens[i + 1])
                    if (w2 == "min" || w2 == "minuten" || w2 == "minuut") && num <= 10000 {
                        durationMinutes = num
                        matched = true
                        advance = 2
                    } else if (w2 == "dag" || w2 == "dagen") && num <= 1000 {
                        durationDays = num
                        matched = true
                        advance = 2
                    } else if (w2 == "uur" || w2 == "u") && startTime != nil && num <= 1000 {
                        // staat er al een tijd, dan is een volgende "N uur" een duur
                        durationMinutes = num * 60
                        matched = true
                        advance = 2
                    }
                }
                if !matched && startTime != nil, let st = splitTime(low(raw)), !st.2 && st.3 {
                    durationMinutes = st.0 * 60   // "2u" als duur
                    matched = true
                }
                if !matched && w == "anderhalf" && i + 1 < n {
                    let w2 = norm(tokens[i + 1])
                    if w2 == "uur" || w2 == "u" { durationMinutes = 90; matched = true; advance = 2 }
                }
                if !matched, let hours = parseCommaHours(raw), i + 1 < n {
                    let w2 = norm(tokens[i + 1])
                    if w2 == "uur" || w2 == "u" {
                        durationMinutes = Int((hours * 60).rounded())   // "1,5 uur"
                        matched = true
                        advance = 2
                    }
                }
                if !matched && w == "kwartier" { durationMinutes = 15; matched = true }
            }

            if matched {
                for k in i..<min(i + advance, n) { consumed[k] = true }
                i += advance
            } else {
                i += 1
            }
        }

        // locatie: alles na het laatste losse woord in / bij / @, mits daar geen datum/tijd meer staat
        var location: String?
        var locWord: Int?
        for j in stride(from: n - 1, through: 0, by: -1) {
            let wj = norm(tokens[j])
            if (wj == "in" || wj == "bij" || wj == "@") && !consumed[j] {
                locWord = j
                break
            }
        }
        if let j = locWord, j + 1 < n {
            var consumedAfter = false
            for k in (j + 1)..<n where consumed[k] { consumedAfter = true; break }
            if !consumedAfter {
                location = tokens[(j + 1)...].joined(separator: " ")
                for k in j..<n { consumed[k] = true }
            }
        }

        // titel uit de niet-verbruikte tokens
        var titleTokens: [String] = []
        for k in 0..<n where !consumed[k] { titleTokens.append(tokens[k]) }
        let stripWords: Set<String> = ["om", "op", "van", "tot", ","]
        var a = 0
        var b = titleTokens.count
        while a < b && stripWords.contains(norm(titleTokens[a])) { a += 1 }
        while b > a && stripWords.contains(norm(titleTokens[b - 1])) { b -= 1 }
        let rawTitle = titleTokens[a..<b].joined(separator: " ")
        guard !rawTitle.isEmpty else { return nil }
        let title = rawTitle.prefix(1).uppercased() + String(rawTitle.dropFirst())

        // start en eind bouwen
        let day = dateDay ?? today
        let dc = calendar.dateComponents([.year, .month, .day], from: day)

        func adjusted(_ h: Int, _ m: Int, loose: Bool, isRange: Bool) -> (Int, Int) {
            var hh = h
            if evening && hh < 12 { hh += 12 }
            else if !morning && !isRange && loose && (1...7).contains(hh) { hh += 12 }
            return (hh, m)
        }

        var isAllDay = true
        var hour = 0
        var minute = 0
        if let st = startTime {
            let t = adjusted(st.0, st.1, loose: st.2, isRange: hasRange)
            hour = t.0
            minute = t.1
            isAllDay = false
        }
        guard let start = calendar.date(from: DateComponents(year: dc.year, month: dc.month, day: dc.day, hour: hour, minute: minute))
        else { return nil }

        var end: Date
        if hasRange, let re = rangeEnd {
            let t = adjusted(re.0, re.1, loose: false, isRange: true)
            guard var e = calendar.date(from: DateComponents(year: dc.year, month: dc.month, day: dc.day, hour: t.0, minute: t.1))
            else { return nil }
            if e <= start, let next = addDays(1, to: e) { e = next }
            end = e
        } else if let dd = durationDays, let e = addDays(dd, to: start) {
            end = e
        } else if isAllDay, let e = addDays(1, to: start) {
            end = e
        } else if let e = calendar.date(byAdding: .minute, value: durationMinutes ?? 60, to: start) {
            end = e
        } else {
            return nil
        }

        return QuickAddResult(title: title, start: start, end: end, isAllDay: isAllDay, location: location)
    }
}
