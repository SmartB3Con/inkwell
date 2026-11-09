import Foundation
import Combine

// MARK: - Time spent per page

struct PageActivity: Codable, Equatable {
    var seconds: Double = 0
    var last: Double = 0
    var sessions: Int = 0
}

/// What the library needs to know about a note's study time (read straight from activity.json).
struct StudySummary: Equatable {
    var total: Double = 0
    /// Seconds per day, keyed "yyyy-MM-dd" (local time).
    var days: [String: Double] = [:]
    /// Last time you engaged with the note (seconds since 2001), 0 if never.
    var last: Double = 0
}

/// How long you actually studied each page of a note: writing, reading, scrolling, Pencil hover.
/// Saved in the note's folder (`activity.json`), so it survives closing the note and the app.
/// Each save *adds* the time since the last save to what's on disk – it never overwrites it – so
/// a page's total only ever grows (closing and quickly reopening a note can't lose time).
final class ActivityStore: ObservableObject {
    /// Goes up whenever time is added, so labels refresh.
    @Published private(set) var revision = 0
    private(set) var pages: [UUID: PageActivity] = [:]
    private(set) var days: [String: Double] = [:]
    /// AFK: seconds each page sat open with nothing happening (see `EngagementTracker`), and per day.
    private(set) var awayPages: [UUID: Double] = [:]
    private(set) var awayDays: [String: Double] = [:]
    /// Added since the last save (seconds and sessions are amounts to add, `last` the newest time).
    private var unsavedPages: [UUID: PageActivity] = [:]
    private var unsavedDays: [String: Double] = [:]
    private var unsavedAwayPages: [UUID: Double] = [:]
    private var unsavedAwayDays: [String: Double] = [:]
    private let url: URL
    private var saveGeneration = 0

    /// Every note's activity file is written on this one queue, so saves never overlap.
    private static let queue = DispatchQueue(label: "inkwell.activity", qos: .utility)

    private struct Stored: Codable {
        var version: Int
        var pages: [String: PageActivity]
        var days: [String: Double]
        /// AFK per page and per day (version 3; older files don't have them).
        var awayPages: [String: Double]?
        var awayDays: [String: Double]?
    }

    init(paths: NotePaths) {
        url = Self.url(for: paths)
        // A closing editor may still have a save queued when this note is reopened.
        guard let stored = Self.queue.sync(execute: { Self.load(url) }) else { return }
        for (key, value) in stored.pages {
            guard let id = UUID(uuidString: key) else { continue }
            pages[id] = value
        }
        days = stored.days
        for (key, value) in stored.awayPages ?? [:] {
            guard let id = UUID(uuidString: key) else { continue }
            awayPages[id] = value
        }
        awayDays = stored.awayDays ?? [:]
    }

    static func url(for paths: NotePaths) -> URL {
        paths.dir.appendingPathComponent("activity.json")
    }

    /// Reads both the current format and the first one (a plain page → activity map).
    private static func load(_ url: URL) -> Stored? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let stored = try? JSONDecoder().decode(Stored.self, from: data) { return stored }
        if let old = try? JSONDecoder().decode([String: PageActivity].self, from: data) {
            return Stored(version: 1, pages: old, days: [:])
        }
        return nil
    }

    /// Adds engaged time to a page (and to that day's total).
    func add(_ seconds: Double, to pageID: UUID, at time: Double) {
        guard seconds > 0, seconds.isFinite, time.isFinite else { return }
        var activity = pages[pageID] ?? PageActivity()
        activity.seconds += seconds
        activity.last = max(activity.last, time)
        pages[pageID] = activity
        var unsaved = unsavedPages[pageID] ?? PageActivity()
        unsaved.seconds += seconds
        unsaved.last = max(unsaved.last, time)
        unsavedPages[pageID] = unsaved
        for (day, amount) in Self.dayAmounts(seconds: seconds, endingAt: time) {
            days[day, default: 0] += amount
            unsavedDays[day, default: 0] += amount
        }
        revision &+= 1
    }

    /// Adds AFK time to a page (and to that day's AFK).
    func addAway(_ seconds: Double, to pageID: UUID, at time: Double) {
        guard seconds > 0, seconds.isFinite, time.isFinite else { return }
        awayPages[pageID, default: 0] += seconds
        unsavedAwayPages[pageID, default: 0] += seconds
        for (day, amount) in Self.dayAmounts(seconds: seconds, endingAt: time) {
            awayDays[day, default: 0] += amount
            unsavedAwayDays[day, default: 0] += amount
        }
        revision &+= 1
    }

    /// You did something on this page now (starts a new session after a 10-minute break).
    func touch(pageID: UUID, at time: Double) {
        var activity = pages[pageID] ?? PageActivity()
        var unsaved = unsavedPages[pageID] ?? PageActivity()
        if activity.last == 0 || time - activity.last > 600 {
            activity.sessions += 1
            unsaved.sessions += 1
        }
        activity.last = max(activity.last, time)
        unsaved.last = max(unsaved.last, time)
        pages[pageID] = activity
        unsavedPages[pageID] = unsaved
    }

    var hasUnsavedTime: Bool {
        !unsavedPages.isEmpty || !unsavedDays.isEmpty || !unsavedAwayPages.isEmpty || !unsavedAwayDays.isEmpty
    }

    /// Adds the time since the last save to the file (in the background, or before returning
    /// with `wait`), then refreshes the totals here from it.
    func save(wait: Bool = false) {
        guard hasUnsavedTime else {
            if wait { Self.queue.sync {} }
            return
        }
        saveGeneration += 1
        let generation = saveGeneration
        let pageDeltas = unsavedPages
        let dayDeltas = unsavedDays
        let awayPageDeltas = unsavedAwayPages
        let awayDayDeltas = unsavedAwayDays
        unsavedPages = [:]
        unsavedDays = [:]
        unsavedAwayPages = [:]
        unsavedAwayDays = [:]
        // If the file can't be read, write everything known here rather than just the new time.
        var everything: [String: PageActivity] = [:]
        for (id, value) in pages { everything[id.uuidString] = value }
        var everythingAway: [String: Double] = [:]
        for (id, value) in awayPages { everythingAway[id.uuidString] = value }
        let fallback = Stored(version: 3, pages: everything, days: days, awayPages: everythingAway, awayDays: awayDays)
        let url = self.url
        let work = {
            var stored: Stored
            if let onDisk = Self.load(url) {
                stored = onDisk
                stored.version = 3
                for (id, delta) in pageDeltas {
                    stored.pages[id.uuidString] = Self.adding(delta, to: stored.pages[id.uuidString])
                }
                for (day, seconds) in dayDeltas {
                    stored.days[day, default: 0] += seconds
                }
                var awayPages = stored.awayPages ?? [:]
                for (id, seconds) in awayPageDeltas {
                    awayPages[id.uuidString, default: 0] += seconds
                }
                stored.awayPages = awayPages
                var awayDays = stored.awayDays ?? [:]
                for (day, seconds) in awayDayDeltas {
                    awayDays[day, default: 0] += seconds
                }
                stored.awayDays = awayDays
            } else {
                stored = fallback
            }
            guard let data = try? JSONEncoder().encode(stored) else { return }
            try? data.write(to: url, options: .atomic)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.saveGeneration == generation else { return }
                self.adopt(stored)
            }
        }
        if wait {
            Self.queue.sync(execute: work)
        } else {
            Self.queue.async(execute: work)
        }
    }

    private static func adding(_ delta: PageActivity, to value: PageActivity?) -> PageActivity {
        var page = value ?? PageActivity()
        page.seconds += delta.seconds
        page.last = max(page.last, delta.last)
        page.sessions += delta.sessions
        return page
    }

    /// What was just saved, plus anything added since.
    private func adopt(_ stored: Stored) {
        var merged: [UUID: PageActivity] = [:]
        for (key, value) in stored.pages {
            guard let id = UUID(uuidString: key) else { continue }
            merged[id] = value
        }
        for (id, delta) in unsavedPages {
            merged[id] = Self.adding(delta, to: merged[id])
        }
        var mergedDays = stored.days
        for (day, seconds) in unsavedDays {
            mergedDays[day, default: 0] += seconds
        }
        var mergedAway: [UUID: Double] = [:]
        for (key, value) in stored.awayPages ?? [:] {
            guard let id = UUID(uuidString: key) else { continue }
            mergedAway[id] = value
        }
        for (id, seconds) in unsavedAwayPages {
            mergedAway[id, default: 0] += seconds
        }
        var mergedAwayDays = stored.awayDays ?? [:]
        for (day, seconds) in unsavedAwayDays {
            mergedAwayDays[day, default: 0] += seconds
        }
        guard merged != pages || mergedDays != days || mergedAway != awayPages || mergedAwayDays != awayDays else { return }
        pages = merged
        days = mergedDays
        awayPages = mergedAway
        awayDays = mergedAwayDays
        revision &+= 1
    }

    func seconds(for pageID: UUID) -> Double {
        pages[pageID]?.seconds ?? 0
    }

    var totalSeconds: Double {
        pages.values.reduce(0) { $0 + $1.seconds }
    }

    var todaySeconds: Double {
        days[Self.dayKey(Date())] ?? 0
    }

    func awaySeconds(for pageID: UUID) -> Double {
        awayPages[pageID] ?? 0
    }

    var totalAwaySeconds: Double {
        awayPages.values.reduce(0, +)
    }

    var todayAwaySeconds: Double {
        awayDays[Self.dayKey(Date())] ?? 0
    }

    func pagesWorked(since date: Date) -> Set<UUID> {
        let since = date.timeIntervalSinceReferenceDate
        return Set(pages.filter { $0.value.last >= since }.map { $0.key })
    }

    // MARK: Library

    static func summary(paths: NotePaths) -> StudySummary {
        guard let stored = load(url(for: paths)) else { return StudySummary() }
        var summary = StudySummary()
        for value in stored.pages.values {
            summary.total += value.seconds
            summary.last = max(summary.last, value.last)
        }
        summary.days = stored.days
        return summary
    }

    // MARK: Formatting

    private static var dayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    /// Split actual elapsed seconds at local midnights (days may be 23 or 25 hours).
    static func dayAmounts(seconds: Double, endingAt time: Double, calendar: Calendar? = nil) -> [String: Double] {
        guard seconds > 0, seconds.isFinite, time.isFinite else { return [:] }
        let calendar = calendar ?? dayCalendar
        var start = Date(timeIntervalSinceReferenceDate: time - seconds)
        let end = Date(timeIntervalSinceReferenceDate: time)
        var amounts: [String: Double] = [:]
        while start < end {
            guard let interval = calendar.dateInterval(of: .day, for: start), interval.end > start else { break }
            let stop = min(end, interval.end)
            amounts[dayKey(start, calendar: calendar), default: 0] += stop.timeIntervalSince(start)
            start = stop
        }
        return amounts
    }

    static func dayKey(_ date: Date, calendar: Calendar? = nil) -> String {
        let parts = (calendar ?? dayCalendar).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(fromDayKey key: String) -> Date? {
        let values = key.split(separator: "-").compactMap { Int($0) }
        guard values.count == 3 else { return nil }
        return dayCalendar.date(from: DateComponents(year: values[0], month: values[1], day: values[2]))
    }

    /// "1 h 5 min", "12 min", "45 s".
    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min" }
        return "\(total) s"
    }

    /// "1h 5m", "12m", "45s" – for small labels.
    static func short(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }
}

// MARK: - Working out real study time

/// Turns what you do in a note into study time. The idea: time only counts while you're
/// actually engaging with a page.
///
/// - Every interaction is a signal: Pencil strokes, touches, scrolling and zooming, and the
///   Pencil hovering over the page.
/// - The first 30 seconds after any signal always count – you're looking at the page.
/// - A longer pause counts in full **only if you carry on afterwards** (up to 3 minutes while
///   writing, 5 minutes on PDF pages – thinking and reading take time). If nothing happens
///   for longer than that, you'd stopped: only those first 30 seconds count.
/// - Leaving the note, switching apps or locking the iPad stops the clock at once.
/// - The time goes to the page you were on (the page under the Pencil when writing).
/// - With the note open, the time that doesn't count is AFK: a longer break after its first
///   30 seconds, and the time before you leave the note. AFK adds up for good too.
final class EngagementTracker: ObservableObject {
    enum Kind {
        case writing, reading, readingPDF
    }

    static let liveWindow: Double = 30

    static func grace(for kind: Kind) -> Double {
        kind == .readingPDF ? 300 : 180
    }

    static var now: Double { Date().timeIntervalSinceReferenceDate }

    private let activity: ActivityStore
    private var last: Double?
    private var kind: Kind = .reading
    /// The page the time is going to.
    @Published private(set) var pageID: UUID?
    private var creditedUntil: Double = 0
    /// Counting right now (something happened in the last 30 seconds).
    @Published private(set) var isLive = false
    /// Away since (seconds since 2001): set once nothing has happened for 30 seconds.
    @Published private(set) var idleSince: Double?

    init(activity: ActivityStore) {
        self.activity = activity
    }

    /// Something happened on a page.
    func note(_ kind: Kind, pageID: UUID?, now: Double = EngagementTracker.now) {
        guard let pageID = pageID ?? self.pageID else { return }
        noteAway(until: now, leaving: false)
        credit(until: now, confirmed: true)
        last = now
        creditedUntil = max(creditedUntil, now)
        self.kind = kind
        if self.pageID != pageID { self.pageID = pageID }
        activity.touch(pageID: pageID, at: now)
        if !isLive { isLive = true }
        if idleSince != nil { idleSince = nil }
    }

    /// Counts the live time so far (called every few seconds so the numbers move).
    func flush(now: Double = EngagementTracker.now) {
        credit(until: now, confirmed: false)
        let live = last.map { now - $0 < Self.liveWindow } ?? false
        if live != isLive { isLive = live }
        if !live, idleSince == nil, let last = last { idleSince = last }
    }

    /// The note was closed or the app went to the background.
    func pause(now: Double = EngagementTracker.now) {
        credit(until: now, confirmed: false)
        noteAway(until: now, leaving: true)
        if idleSince == nil, last != nil { idleSince = min(now, last.map { $0 + Self.liveWindow } ?? now) }
        last = nil
        if isLive { isLive = false }
    }

    /// A break just ended (you came back, or left the note): the part that didn't count as
    /// studying was AFK. A pause you carry on from within the grace counts as studying instead.
    private func noteAway(until now: Double, leaving: Bool) {
        guard let last = last, let pageID = pageID else { return }
        let gap = now - last
        guard leaving || gap > Self.grace(for: kind) else { return }
        activity.addAway(gap - Self.liveWindow, to: pageID, at: now)
    }

    private func credit(until now: Double, confirmed: Bool) {
        guard let last = last, let pageID = pageID else { return }
        let gap = now - last
        var end = min(now, last + Self.liveWindow)
        if confirmed && gap <= Self.grace(for: kind) { end = now }
        let start = max(creditedUntil, last)
        guard end > start else { return }
        activity.add(end - start, to: pageID, at: end)
        creditedUntil = end
    }
}
