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
final class ActivityStore: ObservableObject {
    /// Goes up whenever time is added, so labels refresh.
    @Published private(set) var revision = 0
    private(set) var pages: [UUID: PageActivity] = [:]
    private(set) var days: [String: Double] = [:]
    private(set) var isDirty = false
    private let url: URL

    private struct Stored: Codable {
        var version: Int
        var pages: [String: PageActivity]
        var days: [String: Double]
    }

    init(paths: NotePaths) {
        url = Self.url(for: paths)
        guard let stored = Self.load(url) else { return }
        for (key, value) in stored.pages {
            guard let id = UUID(uuidString: key) else { continue }
            pages[id] = value
        }
        days = stored.days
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
        guard seconds > 0 else { return }
        var activity = pages[pageID] ?? PageActivity()
        activity.seconds += seconds
        activity.last = max(activity.last, time)
        pages[pageID] = activity
        days[Self.dayKey(Date(timeIntervalSinceReferenceDate: time)), default: 0] += seconds
        isDirty = true
        revision &+= 1
    }

    /// You did something on this page now (starts a new session after a 10-minute break).
    func touch(pageID: UUID, at time: Double) {
        var activity = pages[pageID] ?? PageActivity()
        if activity.last == 0 || time - activity.last > 600 {
            activity.sessions += 1
        }
        activity.last = max(activity.last, time)
        pages[pageID] = activity
        isDirty = true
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

    func pagesWorked(since date: Date) -> Set<UUID> {
        let since = date.timeIntervalSinceReferenceDate
        return Set(pages.filter { $0.value.last >= since }.map { $0.key })
    }

    /// Encoded snapshot for writing on a background queue.
    func takeSnapshot() -> (Data, URL)? {
        guard isDirty else { return nil }
        isDirty = false
        var stored: [String: PageActivity] = [:]
        for (id, value) in pages { stored[id.uuidString] = value }
        guard let data = try? JSONEncoder().encode(Stored(version: 2, pages: stored, days: days)) else { return nil }
        return (data, url)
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

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayKey(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    static func date(fromDayKey key: String) -> Date? {
        dayFormatter.date(from: key)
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
    private var pageID: UUID?
    private var creditedUntil: Double = 0
    /// Counting right now (something happened in the last 30 seconds).
    @Published private(set) var isLive = false

    init(activity: ActivityStore) {
        self.activity = activity
    }

    /// Something happened on a page.
    func note(_ kind: Kind, pageID: UUID?, now: Double = EngagementTracker.now) {
        guard let pageID = pageID ?? self.pageID else { return }
        credit(until: now, confirmed: true)
        last = now
        creditedUntil = max(creditedUntil, now)
        self.kind = kind
        self.pageID = pageID
        activity.touch(pageID: pageID, at: now)
        if !isLive { isLive = true }
    }

    /// Counts the live time so far (called every few seconds so the numbers move).
    func flush(now: Double = EngagementTracker.now) {
        credit(until: now, confirmed: false)
        let live = last.map { now - $0 < Self.liveWindow } ?? false
        if live != isLive { isLive = live }
    }

    /// The note was closed or the app went to the background.
    func pause(now: Double = EngagementTracker.now) {
        credit(until: now, confirmed: false)
        last = nil
        if isLive { isLive = false }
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
