import SwiftUI
import Charts

/// Writing pace in strokes a minute: the gauge in the top bar, and the log behind it (every
/// stroke in a note keeps the time it was written, so the log needs no extra recording).
///
/// Scaled for joined-up (cursive) writing, which lifts the pen about one and a half times a
/// word: a word is mostly one stroke, plus i-dots and t-crosses. Under 15 a minute (about 10
/// words) is slow or thinking: green, needle on the left. Up to 35 (about 23 words) is steady
/// writing: yellow, in the middle. Above that you're flat out: red, over on the right.
final class StrokeMeter: ObservableObject {
    static let steady = 15.0
    static let fast = 35.0
    /// The top of the dial.
    static let scale = 60.0
    /// The gauge counts the strokes of the last half minute, so it settles quickly when you stop.
    private static let window = 30.0

    @Published private(set) var perMinute = 0
    private var recent: [Double] = []
    private var timer: Timer?

    deinit {
        timer?.invalidate()
    }

    /// `count` strokes were just written.
    func record(_ count: Int, at now: Double = Date().timeIntervalSinceReferenceDate) {
        guard count > 0 else { return }
        recent.append(contentsOf: repeatElement(now, count: count))
        update(now: now)
        guard timer == nil else { return }
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.update(now: Date().timeIntervalSinceReferenceDate)
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func update(now: Double) {
        recent.removeAll { now - $0 > Self.window }
        let rate = Int((Double(recent.count) * 60 / Self.window).rounded())
        if rate != perMinute { perMinute = rate }
        if recent.isEmpty { stop() }
    }

    static func color(_ perMinute: Int) -> Color {
        let value = Double(perMinute)
        if value < steady { return green }
        return value < fast ? yellow : red
    }

    static func pace(_ perMinute: Int) -> String {
        let value = Double(perMinute)
        if perMinute == 0 { return "Not writing right now" }
        if value < steady { return "Slow – thinking or neat" }
        return value < fast ? "Steady writing" : "Flat out"
    }

    static let green = Color(red: 0.2, green: 0.74, blue: 0.36)
    static let yellow = Color(red: 0.97, green: 0.76, blue: 0.1)
    static let red = Color(red: 0.92, green: 0.26, blue: 0.2)

    // MARK: The log

    struct Minute: Identifiable {
        let id: Date
        let strokes: Int
    }

    struct Day: Identifiable {
        let id: Date
        let strokes: Int
    }

    struct Log {
        /// Today, minute by minute (minutes with writing).
        var today: [Minute]
        /// The last 14 days.
        var days: [Day]
        var total: Int
        var todayTotal: Int
        /// The busiest minute ever, and the average minute with any writing.
        var peak: Int
        var average: Double
    }

    /// From the times strokes were written (seconds since 2001; 0 for ink from before times were kept).
    static func log(times: [Double], now: Date = Date()) -> Log {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var perMinute: [Int: Int] = [:]
        var todayMinutes: [Int: Int] = [:]
        var perDay: [Date: Int] = [:]
        var total = 0
        for time in times where time > 0 {
            total += 1
            let minute = Int((time / 60).rounded(.down))
            perMinute[minute, default: 0] += 1
            let day = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: time))
            perDay[day, default: 0] += 1
            if day == today { todayMinutes[minute, default: 0] += 1 }
        }
        let todayList = todayMinutes.sorted { $0.key < $1.key }
            .map { Minute(id: Date(timeIntervalSinceReferenceDate: Double($0.key) * 60), strokes: $0.value) }
        let days = (0..<14).reversed().compactMap { offset -> Day? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return Day(id: day, strokes: perDay[day] ?? 0)
        }
        let active = Array(perMinute.values)
        return Log(today: todayList, days: days, total: total,
                   todayTotal: todayList.reduce(0) { $0 + $1.strokes },
                   peak: active.max() ?? 0,
                   average: active.isEmpty ? 0 : Double(active.reduce(0, +)) / Double(active.count))
    }
}

// MARK: - The gauge

/// A speedometer for writing pace: green with the needle on the left when slow, yellow in the
/// middle, red with the needle over on the right when you're writing flat out.
struct StrokeGauge: View {
    let perMinute: Int
    var size: CGFloat = 36

    private var line: CGFloat { max(3, size / 9) }

    var body: some View {
        let steady = StrokeMeter.steady / StrokeMeter.scale
        let fast = StrokeMeter.fast / StrokeMeter.scale
        ZStack {
            GaugeArc(start: 0, end: steady).stroke(StrokeMeter.green, style: StrokeStyle(lineWidth: line, lineCap: .round))
            GaugeArc(start: steady, end: fast).stroke(StrokeMeter.yellow, style: StrokeStyle(lineWidth: line))
            GaugeArc(start: fast, end: 1).stroke(StrokeMeter.red, style: StrokeStyle(lineWidth: line, lineCap: .round))
            GaugeNeedle(value: min(1, Double(perMinute) / StrokeMeter.scale))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: max(1.5, line * 0.55), lineCap: .round))
                .animation(.spring(response: 0.6, dampingFraction: 0.65), value: perMinute)
            GaugeHub()
                .fill(Color.primary)
                .frame(width: line * 1.8, height: line * 1.8)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .offset(y: line * 0.9)
        }
        .padding(line / 2)
        .frame(width: size, height: size / 2 + line)
        .accessibilityHidden(true)
    }
}

/// Part of the dial: 0 is the left end, 1 the right, going over the top.
struct GaugeArc: Shape {
    let start: Double
    let end: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.maxY)
        let radius = min(rect.width / 2, rect.height)
        var path = Path()
        path.addArc(center: center, radius: radius,
                    startAngle: .degrees(180 + 180 * start), endAngle: .degrees(180 + 180 * end), clockwise: false)
        return path
    }
}

/// The needle, swinging from the left (0) over the top to the right (1).
struct GaugeNeedle: Shape {
    var value: Double

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.maxY)
        let radius = min(rect.width / 2, rect.height) * 0.78
        let angle = Double.pi + Double.pi * min(max(value, 0), 1)
        var path = Path()
        path.move(to: center)
        path.addLine(to: CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle))))
        return path
    }
}

struct GaugeHub: Shape {
    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect)
    }
}

// MARK: - Top bar

/// The gauge and the number in the top bar; tap for the log.
struct StrokeMeterButton: View {
    let session: NoteSession
    @ObservedObject var meter: StrokeMeter
    @State private var showLog = false

    var body: some View {
        Button {
            showLog = true
        } label: {
            HStack(spacing: 5) {
                StrokeGauge(perMinute: meter.perMinute, size: 34)
                Text("\(meter.perMinute)")
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(meter.perMinute == 0 ? .secondary : StrokeMeter.color(meter.perMinute))
                    .frame(minWidth: 18, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Writing pace: \(meter.perMinute) strokes a minute")
        .popover(isPresented: $showLog) {
            StrokeLogView(session: session, meter: meter)
        }
    }
}

// MARK: - The log

/// Strokes per minute today, strokes a day for two weeks, and the note's records.
struct StrokeLogView: View {
    let session: NoteSession
    @ObservedObject var meter: StrokeMeter
    @State private var log: StrokeMeter.Log?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                StrokeGauge(perMinute: meter.perMinute, size: 76)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(meter.perMinute) strokes a minute")
                        .font(.title3.weight(.bold))
                    Text(StrokeMeter.pace(meter.perMinute))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(meter.perMinute == 0 ? .secondary : StrokeMeter.color(meter.perMinute))
                }
            }

            if let log = log {
                HStack(spacing: 10) {
                    stat("Today", "\(log.todayTotal)")
                    stat("Busiest minute", "\(log.peak)")
                    stat("Average minute", String(format: "%.0f", log.average))
                    stat("In this note", "\(log.total)")
                }
                section("Today, minute by minute")
                if log.today.isEmpty {
                    Text("Nothing written in this note today yet.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    Chart(log.today) { minute in
                        BarMark(x: .value("Time", minute.id, unit: .minute), y: .value("Strokes", minute.strokes))
                            .foregroundStyle(StrokeMeter.color(minute.strokes))
                    }
                    .frame(height: 140)
                }
                section("The last two weeks")
                Chart(log.days) { day in
                    BarMark(x: .value("Day", day.id, unit: .day), y: .value("Strokes", day.strokes))
                        .foregroundStyle(Theme.accent)
                }
                .frame(height: 110)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }

            Text("Scaled for joined-up writing (about 1½ strokes a word): green under \(Int(StrokeMeter.steady)) a minute, yellow up to \(Int(StrokeMeter.fast)), red above.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 400)
        .task {
            let times = await session.strokeTimes()
            log = StrokeMeter.log(times: times)
        }
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.heavy))
            .foregroundColor(.secondary)
            .textCase(.uppercase)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
