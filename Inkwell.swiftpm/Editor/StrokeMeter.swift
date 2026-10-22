import SwiftUI
import Charts

/// Writing pace in strokes a second, averaged: the gauge in the top bar, and the log behind it
/// (every stroke in a note keeps the time it was written, so the log needs no extra recording).
///
/// The gauge is a running average over the last few seconds, updated four times a second, so
/// the needle rises as you write and sinks smoothly when you stop.
///
/// Scaled for joined-up (cursive) writing, which lifts the pen about one and a half times a
/// word: a word is mostly one stroke, plus i-dots and t-crosses. Under 0.25 a second (about 10
/// words a minute) is slow or thinking: green, needle on the left. Up to 0.6 (about 24 words a
/// minute) is steady writing: yellow, in the middle. Above that you're flat out: red, on the right.
final class StrokeMeter: ObservableObject {
    static let steady = 0.25
    static let fast = 0.6
    /// The top of the dial: a stroke a second.
    static let scale = 1.0
    /// Seconds the average looks back over.
    private static let smoothing = 5.0

    /// Strokes a second, to one decimal place.
    @Published private(set) var perSecond = 0.0
    /// Recent strokes, each fading away over `smoothing` seconds (their sum / smoothing = the rate).
    private var level = 0.0
    private var lastUpdate = Date().timeIntervalSinceReferenceDate
    private var timer: Timer?
    private var tickerInterval = 0.25

    deinit {
        timer?.invalidate()
    }

    /// `count` strokes were just written.
    func record(_ count: Int, at now: Double = Date().timeIntervalSinceReferenceDate) {
        guard count > 0 else { return }
        fade(to: now)
        level += Double(count)
        publish()
        let interval = EnergyPolicy.shared.snapshot.reduceEffects ? 0.5 : 0.25
        guard timer == nil || tickerInterval != interval else { return }
        timer?.invalidate()
        tickerInterval = interval
        let ticker = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        ticker.tolerance = interval * 0.2
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        level = 0
        if perSecond != 0 { perSecond = 0 }
    }

    private func tick() {
        fade(to: Date().timeIntervalSinceReferenceDate)
        publish()
        // Once the rounded display is zero there is no remaining visible decay to animate.
        if perSecond == 0 {
            level = 0
            publish()
            stop()
        }
    }

    private func fade(to now: Double) {
        let elapsed = now - lastUpdate
        if elapsed > 0 { level *= exp(-elapsed / Self.smoothing) }
        lastUpdate = now
    }

    private func publish() {
        let rate = (level / Self.smoothing * 10).rounded() / 10
        if rate != perSecond { perSecond = rate }
    }

    static func color(_ perSecond: Double) -> Color {
        if perSecond < steady { return green }
        return perSecond < fast ? yellow : red
    }

    static func pace(_ perSecond: Double) -> String {
        if perSecond == 0 { return "Not writing right now" }
        if perSecond < steady { return "Slow – thinking or neat" }
        return perSecond < fast ? "Steady writing" : "Flat out"
    }

    /// "0.4/s"
    static func label(_ perSecond: Double) -> String {
        String(format: "%.1f/s", perSecond)
    }

    static let green = Color(red: 0.2, green: 0.74, blue: 0.36)
    static let yellow = Color(red: 0.97, green: 0.76, blue: 0.1)
    static let red = Color(red: 0.92, green: 0.26, blue: 0.2)

    // MARK: The log

    struct Minute: Identifiable {
        let id: Date
        let strokes: Int
        /// That minute's average, in strokes a second.
        var perSecond: Double { Double(strokes) / 60 }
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
        /// Strokes a second in the busiest minute ever, and in an average minute with any writing.
        var peak: Double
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
                   peak: Double(active.max() ?? 0) / 60,
                   average: active.isEmpty ? 0 : Double(active.reduce(0, +)) / Double(active.count) / 60)
    }
}

// MARK: - The gauge

/// A speedometer for writing pace: green with the needle on the left when slow, yellow in the
/// middle, red with the needle over on the right when you're writing flat out.
struct StrokeGauge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Strokes a second.
    let rate: Double
    var size: CGFloat = 36

    private var line: CGFloat { max(3, size / 9) }

    var body: some View {
        let steady = StrokeMeter.steady / StrokeMeter.scale
        let fast = StrokeMeter.fast / StrokeMeter.scale
        ZStack {
            GaugeArc(start: 0, end: steady).stroke(StrokeMeter.green, style: StrokeStyle(lineWidth: line, lineCap: .round))
            GaugeArc(start: steady, end: fast).stroke(StrokeMeter.yellow, style: StrokeStyle(lineWidth: line))
            GaugeArc(start: fast, end: 1).stroke(StrokeMeter.red, style: StrokeStyle(lineWidth: line, lineCap: .round))
            GaugeNeedle(value: min(1, rate / StrokeMeter.scale))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: max(1.5, line * 0.55), lineCap: .round))
                .animation(reduceMotion || EnergyPolicy.shared.snapshot.reduceEffects ? nil : .spring(response: 0.45, dampingFraction: 0.7), value: rate)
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
                StrokeGauge(rate: meter.perSecond, size: 34)
                Text(StrokeMeter.label(meter.perSecond))
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(meter.perSecond == 0 ? .secondary : StrokeMeter.color(meter.perSecond))
                    .frame(minWidth: 36, alignment: .leading)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Writing pace: \(String(format: "%.1f", meter.perSecond)) strokes a second")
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
                StrokeGauge(rate: meter.perSecond, size: 76)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: "%.1f strokes a second", meter.perSecond))
                        .font(.title3.weight(.bold))
                    Text(StrokeMeter.pace(meter.perSecond))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(meter.perSecond == 0 ? .secondary : StrokeMeter.color(meter.perSecond))
                    Text("averaged over the last few seconds")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let log = log {
                HStack(spacing: 10) {
                    stat("Strokes today", "\(log.todayTotal)")
                    stat("Busiest minute", StrokeMeter.label(log.peak))
                    stat("While writing", StrokeMeter.label(log.average))
                    stat("In this note", "\(log.total)")
                }
                section("Today: strokes a second, each minute's average")
                if log.today.isEmpty {
                    Text("Nothing written in this note today yet.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    Chart(log.today) { minute in
                        BarMark(x: .value("Time", minute.id, unit: .minute), y: .value("Strokes a second", minute.perSecond))
                            .foregroundStyle(StrokeMeter.color(minute.perSecond))
                    }
                    .frame(height: 140)
                }
                section("Strokes a day, the last two weeks")
                Chart(log.days) { day in
                    BarMark(x: .value("Day", day.id, unit: .day), y: .value("Strokes", day.strokes))
                        .foregroundStyle(Theme.accent)
                }
                .frame(height: 110)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }

            Text("Scaled for joined-up writing (about 1½ strokes a word): green under 0.25 a second (15 a minute), yellow up to 0.6 (35 a minute), red above.")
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
