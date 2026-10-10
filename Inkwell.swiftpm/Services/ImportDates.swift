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
}
