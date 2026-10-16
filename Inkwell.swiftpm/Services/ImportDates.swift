import Foundation

/// Working out when an imported note was last written in. Notability's own "modified" date is
/// usually right, but an update or sync can stamp one date on many old notes at once. Then the
/// time of the newest ink (from the note's .ntb) is used, or when the note was made.
enum ImportDates {
    /// One note's date for working out when it was written in (`stamped`).
    struct DatedNote {
        let modified: Date
        let created: Date?
    }

    /// Which of these dates an app stamped on lots of notes at once rather than you writing in
    /// them: six or more notes "changed" within seconds of each other (most under half a minute
    /// apart, faster than anyone edits notes) although they were made at least a week apart.
    static func stamped(_ notes: [DatedNote]) -> [Bool] {
        var flags = [Bool](repeating: false, count: notes.count)
        let order = notes.indices.sorted { notes[$0].modified < notes[$1].modified }
        var start = 0
        while start < order.count {
            var end = start
            while end + 1 < order.count,
                  notes[order[end + 1]].modified.timeIntervalSince(notes[order[end]].modified) <= 120 {
                end += 1
            }
            let run = Array(order[start...end])
            if run.count >= 6 {
                let gaps = zip(run, run.dropFirst()).map { notes[$1].modified.timeIntervalSince(notes[$0].modified) }.sorted()
                let made = run.compactMap { notes[$0].created }
                if gaps[gaps.count / 2] <= 30, let first = made.min(), let last = made.max(),
                   last.timeIntervalSince(first) >= 7 * 86_400 {
                    for index in run { flags[index] = true }
                }
            }
            start = end + 1
        }
        return flags
    }

    /// When a note was last written in: the later of Notability's date (nil when it was stamped)
    /// and its newest ink; else when it was made; else `fallback`. Never before it was made, before
    /// the day in a title like "Note 2 October 2026", or in the future.
    static func lastWritten(notabilityDate: Date?, ink: Date?, created: Date?, title: String?, fallback: Date) -> Date {
        var date = [notabilityDate, ink].compactMap { $0 }.max() ?? created ?? fallback
        if let created = created { date = max(date, created) }
        if let day = title.flatMap(titleDate) { date = max(date, day) }
        return min(date, Date())
    }

    /// Notability names a new note after the day it was made: "Note 2 October 2026",
    /// "Note 2 Oct 2026 at 14:05", "Note Oct 2, 2026".
    static func titleDate(_ title: String) -> Date? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("note "),
              trimmed.range(of: #"\b(19|20)\d\d\b"#, options: .regularExpression) != nil,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let rest = String(trimmed.dropFirst(5))
        let length = (rest as NSString).length
        guard let match = detector.firstMatch(in: rest, options: [], range: NSRange(location: 0, length: length)),
              let date = match.date, match.range.length * 3 >= length * 2 else { return nil }
        // Without a time in the title, only the day is known.
        return rest.contains(":") ? date : Calendar.current.startOfDay(for: date)
    }

    // MARK: The date in a title, for sorting

    /// Whether this iPad writes dates day first (2/10/26 is 2 October), as most of the world does.
    static let dayFirst: Bool = {
        let format = DateFormatter.dateFormat(fromTemplate: "dMy", options: 0, locale: .current) ?? "d/M/y"
        guard let day = format.firstIndex(of: "d"), let month = format.firstIndex(of: "M") else { return true }
        return day < month
    }()

    /// The date written anywhere in a title: "Note 2 October 2026", "CW 2nd Oct",
    /// "Oct 2, 2026 at 14:05", "Physics 2/10/26", "2026-10-02", "WPH11 June 2019" (the 1st).
    /// Without a year, the year that puts it nearest to when the note was `made` (no `made`, no
    /// date). Numbers are read the way this iPad writes dates, unless one can only be the day.
    static func dateInTitle(_ title: String, made: Date? = nil, dayFirst: Bool = ImportDates.dayFirst) -> Date? {
        let text = title as NSString
        var found: (range: NSRange, day: TitleDay)?
        for pattern in titlePatterns {
            for match in pattern.regex.matches(in: title, range: NSRange(location: 0, length: text.length)) {
                guard let day = pattern.read(match, text, dayFirst) else { continue }
                // The first date in the title wins.
                if let earlier = found, earlier.range.location <= match.range.location { break }
                found = (match.range, day)
                break
            }
        }
        guard let found = found else { return nil }

        var hour = 0
        var minute = 0
        let end = found.range.location + found.range.length
        if let time = titleTime?.firstMatch(in: title, options: .anchored, range: NSRange(location: end, length: text.length - end)),
           let h = group(time, 1, text).flatMap({ Int($0) }), let m = group(time, 2, text).flatMap({ Int($0) }) {
            hour = h
            minute = m
            if let half = group(time, 3, text)?.lowercased() {
                if hour == 12 { hour = 0 }
                if half == "p" { hour += 12 }
            }
            if !(0..<24).contains(hour) || !(0..<60).contains(minute) {
                hour = 0
                minute = 0
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func date(in year: Int) -> Date? {
            let components = DateComponents(year: year, month: found.day.month, day: found.day.day, hour: hour, minute: minute)
            return components.isValidDate(in: calendar) ? calendar.date(from: components) : nil
        }
        if let year = found.day.year {
            return (1900...2100).contains(year) ? date(in: year) : nil
        }
        guard let made = made else { return nil }
        let year = calendar.component(.year, from: made)
        return [year - 1, year, year + 1].compactMap(date(in:))
            .min { abs($0.timeIntervalSince(made)) < abs($1.timeIntervalSince(made)) }
    }

    private struct TitleDay {
        let day: Int
        let month: Int
        let year: Int?
    }

    private struct TitlePattern {
        let regex: NSRegularExpression
        /// The day it found, or nil if it isn't one (31 February, 3.4.12).
        let read: (NSTextCheckingResult, NSString, Bool) -> TitleDay?
    }

    private static let titlePatterns: [TitlePattern] = {
        // English month names and abbreviations, as whole words ("mar" in "marks" isn't March).
        let monthName = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?"#
        func pattern(_ source: String, _ read: @escaping (NSTextCheckingResult, NSString, Bool) -> TitleDay?) -> TitlePattern? {
            guard let regex = try? NSRegularExpression(pattern: source, options: [.caseInsensitive]) else { return nil }
            return TitlePattern(regex: regex, read: read)
        }
        let patterns: [TitlePattern?] = [
            // 2 October 2026, 2nd of Oct, 2-Oct-26
            pattern(#"(?<![\w/.:-])(\d{1,2})(?:st|nd|rd|th)?[\s/-]*(?:of\s+)?"# + monthName + #"(?:[\s,/-]*(\d{4}|'?\d{2})(?![\w:]))?"#) { match, text, _ in
                guard let day = ImportDates.group(match, 1, text).flatMap({ Int($0) }),
                      let month = ImportDates.group(match, 2, text).flatMap(ImportDates.monthNumber) else { return nil }
                return TitleDay(day: day, month: month, year: ImportDates.year(ImportDates.group(match, 3, text)))
            },
            // October 2, 2026; Oct 2nd
            pattern(#"(?<!\w)"# + monthName + #"[\s,-]*(\d{1,2})(?:st|nd|rd|th)?(?![\d:])(?:[\s,]*(\d{4})(?!\d))?"#) { match, text, _ in
                guard let month = ImportDates.group(match, 1, text).flatMap(ImportDates.monthNumber),
                      let day = ImportDates.group(match, 2, text).flatMap({ Int($0) }) else { return nil }
                return TitleDay(day: day, month: month, year: ImportDates.year(ImportDates.group(match, 3, text)))
            },
            // 2026-10-02
            pattern(#"(?<![\w/.:-])((?:19|20)\d{2})([-./])(\d{1,2})\2(\d{1,2})(?![\w/.:-])"#) { match, text, _ in
                guard let year = ImportDates.group(match, 1, text).flatMap({ Int($0) }),
                      let month = ImportDates.group(match, 3, text).flatMap({ Int($0) }),
                      let day = ImportDates.group(match, 4, text).flatMap({ Int($0) }) else { return nil }
                return TitleDay(day: day, month: month, year: year)
            },
            // 2/10/26, 02-10-2026, 2.10.2026 (with a year, so "Q3/4" and "11/01" aren't dates;
            // dots need all four digits, so section numbers like 3.4.12 aren't either)
            pattern(#"(?<![\w/.:-])(\d{1,2})([-./])(\d{1,2})\2(\d{4}|\d{2})(?![\w/.:-])"#) { match, text, dayFirst in
                guard let first = ImportDates.group(match, 1, text).flatMap({ Int($0) }),
                      let second = ImportDates.group(match, 3, text).flatMap({ Int($0) }),
                      let yearText = ImportDates.group(match, 4, text),
                      !(ImportDates.group(match, 2, text) == "." && yearText.count == 2) else { return nil }
                let readDayFirst = first > 12 ? true : (second > 12 ? false : dayFirst)
                return TitleDay(day: readDayFirst ? first : second, month: readDayFirst ? second : first,
                                year: ImportDates.year(yearText))
            },
            // June 2019 (a past paper's exam session): the 1st
            pattern(#"(?<!\w)"# + monthName + #"[\s,'-]*((?:19|20)\d{2})(?!\d)"#) { match, text, _ in
                guard let month = ImportDates.group(match, 1, text).flatMap(ImportDates.monthNumber) else { return nil }
                return TitleDay(day: 1, month: month, year: ImportDates.year(ImportDates.group(match, 2, text)))
            },
        ]
        return patterns.compactMap { $0 }
    }()

    /// A time straight after the date: "at 14:05", ", 2:05 pm".
    private static let titleTime = try? NSRegularExpression(
        pattern: #"[\s,]*(?:at\s+|@\s*)?(\d{1,2}):(\d{2})(?:\s*([ap])\.?m\b\.?)?"#, options: [.caseInsensitive])

    private static func group(_ match: NSTextCheckingResult, _ index: Int, _ text: NSString) -> String? {
        let range = match.range(at: index)
        return range.location == NSNotFound ? nil : text.substring(with: range)
    }

    private static func monthNumber(_ name: String) -> Int? {
        // "Topic 5 may help" isn't 5 May.
        guard name != "may" else { return nil }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return months.firstIndex(of: String(name.lowercased().prefix(3))).map { $0 + 1 }
    }

    /// "2026" → 2026, "26" or "'26" → 2026. Nil when there's no year.
    private static func year(_ text: String?) -> Int? {
        guard let digits = text?.filter({ $0.isNumber }), let value = Int(digits) else { return nil }
        guard digits.count == 2 else { return value }
        return value < 70 ? 2000 + value : 1900 + value
    }
}
