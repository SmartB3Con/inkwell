import Foundation

/// Everything that happened to a page's ink, in order. Drives the page replay and time tracking.
enum HistoryEvent {
    /// The page's ink when history started (work from before this feature existed).
    case snapshot(time: Double, strokes: [InkStroke])
    case add(time: Double, strokes: [InkStroke])
    case remove(time: Double, ids: [UUID])

    var time: Double {
        switch self {
        case .snapshot(let t, _), .add(let t, _), .remove(let t, _):
            return t
        }
    }
}

/// Append-only binary log per page: `history/<pageID>.hist`.
enum PageHistoryLog {
    private static let magic: [UInt8] = Array("HST1".utf8)

    static func url(for pageID: UUID, paths: NotePaths) -> URL {
        paths.dir.appendingPathComponent("history", isDirectory: true)
            .appendingPathComponent("\(pageID.uuidString).hist")
    }

    static func exists(for pageID: UUID, paths: NotePaths) -> Bool {
        FileManager.default.fileExists(atPath: url(for: pageID, paths: paths).path)
    }

    /// Call from a background queue.
    static func append(_ events: [HistoryEvent], pageID: UUID, paths: NotePaths) {
        guard !events.isEmpty else { return }
        var writer = ByteWriter()
        for event in events {
            switch event {
            case .snapshot(let time, let strokes):
                writer.u8(1)
                writer.f64(time)
                writer.u32(UInt32(strokes.count))
                for stroke in strokes { InkCodec.write(stroke, to: &writer) }
            case .add(let time, let strokes):
                writer.u8(2)
                writer.f64(time)
                writer.u32(UInt32(strokes.count))
                for stroke in strokes { InkCodec.write(stroke, to: &writer) }
            case .remove(let time, let ids):
                writer.u8(3)
                writer.f64(time)
                writer.u32(UInt32(ids.count))
                for id in ids { writer.uuid(id) }
            }
        }

        let fm = FileManager.default
        let file = url(for: pageID, paths: paths)
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: file.path) {
            try? Data(magic + writer.bytes).write(to: file)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(writer.bytes))
    }

    static func load(pageID: UUID, paths: NotePaths) -> [HistoryEvent] {
        guard let data = try? Data(contentsOf: url(for: pageID, paths: paths)) else { return [] }
        var reader = ByteReader(bytes: [UInt8](data))
        let header = (0..<4).compactMap { _ in reader.u8() }
        guard header == magic else { return [] }

        var events: [HistoryEvent] = []
        while reader.remaining > 0 {
            guard let type = reader.u8(), let time = reader.f64(), let count = reader.u32() else { break }
            switch type {
            case 1, 2:
                var strokes: [InkStroke] = []
                for _ in 0..<count {
                    guard let stroke = InkCodec.read(from: &reader) else { return events }
                    strokes.append(stroke)
                }
                events.append(type == 1 ? .snapshot(time: time, strokes: strokes) : .add(time: time, strokes: strokes))
            case 3:
                var ids: [UUID] = []
                for _ in 0..<count {
                    guard let id = reader.uuid() else { return events }
                    ids.append(id)
                }
                events.append(.remove(time: time, ids: ids))
            default:
                return events
            }
        }
        return events
    }

    /// Works out what changed between two versions of a page's ink.
    static func diff(from previous: [InkStroke], to new: [InkStroke], time: Double, useStrokeTime: Bool) -> [HistoryEvent] {
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newIDs = Set(new.map { $0.id })
        var removed = previous.filter { !newIDs.contains($0.id) }.map { $0.id }
        var added: [InkStroke] = []
        for stroke in new {
            if let before = old[stroke.id] {
                if before != stroke {
                    removed.append(stroke.id)
                    added.append(stroke)
                }
            } else {
                added.append(stroke)
            }
        }

        var events: [HistoryEvent] = []
        if !removed.isEmpty {
            events.append(.remove(time: time, ids: removed))
        }
        if !added.isEmpty {
            let start = added.map { $0.time }.filter { $0 > 0 }.min()
            events.append(.add(time: useStrokeTime ? (start ?? time) : time, strokes: added))
        }
        return events
    }
}

// MARK: - Time spent per page

struct PageActivity: Codable, Equatable {
    var seconds: Double = 0
    var last: Double = 0
    var sessions: Int = 0
}

/// Running totals of how long you've worked on each page. Pauses longer than two minutes
/// don't count; a break of ten minutes or more starts a new session.
final class ActivityStore: ObservableObject {
    @Published private(set) var minutes: [UUID: Int] = [:]
    private(set) var pages: [UUID: PageActivity] = [:]
    private(set) var isDirty = false
    private let url: URL

    init(paths: NotePaths) {
        url = paths.dir.appendingPathComponent("activity.json")
        if let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode([String: PageActivity].self, from: data) {
            for (key, value) in stored {
                guard let id = UUID(uuidString: key) else { continue }
                pages[id] = value
                minutes[id] = Int(value.seconds / 60)
            }
        }
    }

    func record(pageID: UUID, start: Double, end: Double) {
        var activity = pages[pageID] ?? PageActivity()
        let gap = start - activity.last
        if activity.last == 0 || gap > 600 {
            activity.sessions += 1
        }
        if activity.last > 0, gap >= 0, gap < 120 {
            activity.seconds += max(0, end - activity.last)
        } else {
            activity.seconds += max(1, end - start)
        }
        activity.last = max(activity.last, end)
        pages[pageID] = activity
        isDirty = true
        let whole = Int(activity.seconds / 60)
        if minutes[pageID] != whole { minutes[pageID] = whole }
    }

    func seconds(for pageID: UUID) -> Double {
        pages[pageID]?.seconds ?? 0
    }

    var totalSeconds: Double {
        pages.values.reduce(0) { $0 + $1.seconds }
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
        guard let data = try? JSONEncoder().encode(stored) else { return nil }
        return (data, url)
    }

    static func format(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min" }
        return total > 0 ? "<1 min" : "0 min"
    }
}
