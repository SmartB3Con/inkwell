import SwiftUI
import AudioToolbox

/// The study timer (countdown or stopwatch). There is one for the whole app: it keeps running
/// when you leave a note or close the app, and shows in the library while it's going.
final class StudyTimer: ObservableObject {
    static let shared = StudyTimer()

    enum Mode: String, CaseIterable, Identifiable, Codable {
        case countdown, stopwatch

        var id: String { rawValue }
        var title: String { self == .countdown ? "Countdown" : "Stopwatch" }
    }

    @Published var mode: Mode = .countdown { didSet { persist() } }
    @Published var duration: TimeInterval = 25 * 60 { didSet { persist() } }
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isRunning = false
    /// Set when a countdown reaches zero.
    @Published var finished = false
    @Published var offerMarking = true { didSet { persist() } }
    /// Stopwatch laps: the total time at each Lap tap.
    @Published private(set) var laps: [TimeInterval] = []

    /// When this run was first started – used to find the pages you worked on.
    private(set) var startedAt: Date?
    private var resumedAt: Date?
    private var accumulated: TimeInterval = 0
    private var ticker: Timer?
    private var restoring = false
    private var observers: [NSObjectProtocol] = []

    private static let storageKey = "Inkwell.StudyTimer.v1"

    private struct Saved: Codable {
        var mode: Mode
        var duration: TimeInterval
        var accumulated: TimeInterval
        var startedAt: Date?
        var resumedAt: Date?
        var offerMarking: Bool
        var laps: [TimeInterval]?
    }

    var hasStarted: Bool { startedAt != nil }
    var remaining: TimeInterval { max(0, duration - elapsed) }
    var progress: Double { mode == .countdown ? min(1, elapsed / max(duration, 1)) : 0 }
    var display: String { Self.clock(mode == .countdown ? remaining : elapsed) }
    /// Time in the lap that's running now.
    var currentLap: TimeInterval { max(0, elapsed - (laps.last ?? 0)) }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ticker?.invalidate()
            self?.ticker = nil
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            self.tick() // elapsed time comes from dates, including time spent outside the app
            if self.isRunning { self.startTicker() }
        })
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        restoring = true
        mode = saved.mode
        duration = saved.duration
        offerMarking = saved.offerMarking
        accumulated = saved.accumulated
        startedAt = saved.startedAt
        resumedAt = saved.resumedAt
        laps = saved.laps ?? []
        elapsed = accumulated + (resumedAt.map { Date().timeIntervalSince($0) } ?? 0)
        restoring = false
        // Still running from before (the clock kept going while the app was closed).
        if resumedAt != nil {
            isRunning = true
            startTicker()
            tick()
        }
    }

    deinit {
        ticker?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func start() {
        if startedAt == nil { startedAt = Date() }
        resumedAt = Date()
        isRunning = true
        finished = false
        startTicker()
        persist()
    }

    func pause() {
        bank()
        isRunning = false
        ticker?.invalidate()
        ticker = nil
        persist()
    }

    /// Marks a lap (stopwatch, while it's running).
    func lap() {
        guard mode == .stopwatch, isRunning else { return }
        let now = accumulated + (resumedAt.map { Date().timeIntervalSince($0) } ?? 0)
        laps.append(now)
        persist()
    }

    func reset() {
        ticker?.invalidate()
        isRunning = false
        elapsed = 0
        accumulated = 0
        laps = []
        startedAt = nil
        resumedAt = nil
        finished = false
        persist()
    }

    func setMinutes(_ minutes: Int) {
        reset()
        mode = .countdown
        duration = TimeInterval(min(max(1, minutes), Self.maxMinutes) * 60)
    }

    static let maxMinutes = 180

    /// The countdown's length in whole minutes.
    var minutes: Int { Int((duration / 60).rounded()) }

    private func startTicker() {
        ticker?.invalidate()
        ticker = nil
        guard UIApplication.shared.applicationState != .background else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard isRunning, let resumed = resumedAt else { return }
        let value = accumulated + Date().timeIntervalSince(resumed)
        if mode == .countdown && value >= duration {
            accumulated = duration
            resumedAt = nil
            elapsed = duration
            isRunning = false
            ticker?.invalidate()
            ticker = nil
            finished = true
            persist()
            AudioServicesPlaySystemSound(1005)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }
        if Int(value) != Int(elapsed) { elapsed = value }   // publish once a second
    }

    private func bank() {
        if let resumed = resumedAt {
            accumulated += Date().timeIntervalSince(resumed)
            resumedAt = nil
            elapsed = accumulated
        }
    }

    private func persist() {
        guard !restoring else { return }
        let saved = Saved(mode: mode, duration: duration, accumulated: accumulated,
                          startedAt: startedAt, resumedAt: resumedAt, offerMarking: offerMarking, laps: laps)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func clock(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }
}

// MARK: - "Time's up" alert

struct TimerFinishedAlert: ViewModifier {
    @ObservedObject var timer: StudyTimer
    let onMark: () -> Void

    func body(content: Content) -> some View {
        content.alert("Time's up!", isPresented: $timer.finished) {
            if timer.offerMarking {
                Button("Mark It with ChatGPT") { onMark() }
            }
            Button("Keep Going") {
                timer.reset()
                timer.mode = .stopwatch
                timer.start()
            }
            Button("Done", role: .cancel) { timer.reset() }
        } message: {
            Text("Your \(Int(timer.duration / 60))-minute timer has finished.")
        }
    }
}

/// "Time's up" in the library, where there's no note open to mark.
struct LibraryTimerAlert: ViewModifier {
    @ObservedObject var timer: StudyTimer
    let active: Bool

    func body(content: Content) -> some View {
        content.alert("Time's up!", isPresented: Binding(
            get: { timer.finished && active },
            set: { if !$0 { timer.finished = false } }
        )) {
            Button("Keep Going") {
                timer.reset()
                timer.mode = .stopwatch
                timer.start()
            }
            Button("Done", role: .cancel) { timer.reset() }
        } message: {
            Text("Your \(Int(timer.duration / 60))-minute timer has finished.")
        }
    }
}

/// The tool switch after a Pencil squeeze or double-tap: the tool you had and the one you
/// switched to, with a highlight that slides between them. While you hold a squeeze it stays
/// on the eraser, then slides back when you let go and fades.
struct PencilToastView: View {
    @ObservedObject var tools: ToolState
    @Namespace private var highlight

    var body: some View {
        ZStack {
            if let change = tools.pencilSwitch {
                chip(change)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.86).combined(with: .opacity),
                        removal: .scale(scale: 0.96).combined(with: .opacity)
                    ))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: tools.pencilSwitch)
    }

    private func chip(_ change: ToolState.PencilSwitch) -> some View {
        let current = change.onBorrowed ? change.borrowed : change.home
        return HStack(spacing: 10) {
            HStack(spacing: 2) {
                slot(change.home, active: !change.onBorrowed)
                slot(change.borrowed, active: change.onBorrowed)
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.1)))
            Text(current.title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(minWidth: 76, alignment: .leading)
                .id(current)
                .transition(.opacity)
        }
        .padding(.leading, 5)
        .padding(.trailing, 14)
        .padding(.vertical, 5)
        .background(Capsule().fill(Theme.ink.opacity(0.95)))
        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current.title)
    }

    private func slot(_ tool: EditorTool, active: Bool) -> some View {
        Image(systemName: tool.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(active ? Theme.ink : Color.white.opacity(0.55))
            .frame(width: 34, height: 34)
            .background {
                if active {
                    Circle()
                        .fill(Color.white)
                        .matchedGeometryEffect(id: "active", in: highlight)
                }
            }
            .scaleEffect(active ? 1 : 0.88)
    }
}

// MARK: - Nav bar pill

struct TimerPill: View {
    @ObservedObject var timer: StudyTimer
    let activity: ActivityStore
    let currentPageID: () -> UUID?
    @State private var showPanel = false

    var body: some View {
        Button {
            showPanel = true
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: timer.mode == .countdown ? 1 - timer.progress : 1)
                        .stroke(timer.isRunning ? Theme.accent : Color.secondary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 16, height: 16)
                if timer.hasStarted {
                    Text(timer.display)
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                }
            }
            .padding(.horizontal, timer.hasStarted ? 10 : 8)
            .frame(minWidth: 44, minHeight: 44)
            .background(Capsule().fill(timer.isRunning ? Theme.accent.opacity(0.12) : Color.clear))
        }
        .accessibilityLabel("Timer")
        .popover(isPresented: $showPanel) {
            TimerPanel(timer: timer, activity: activity, pageID: currentPageID())
        }
    }
}

// MARK: - Timer panel

struct TimerPanel: View {
    @ObservedObject var timer: StudyTimer
    /// Nil in the library (no note open).
    let activity: ActivityStore?
    let pageID: UUID?
    private let presets = [5, 10, 15, 25, 45, 60]

    private var minutes: Binding<Int> {
        Binding(get: { timer.minutes }, set: { timer.setMinutes($0) })
    }

    var body: some View {
        VStack(spacing: 18) {
            Picker("Mode", selection: $timer.mode) {
                ForEach(StudyTimer.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(timer.hasStarted)

            if timer.mode == .countdown && !timer.hasStarted {
                TimerDial(minutes: minutes)
                    .frame(width: 220, height: 220)
            } else {
                runningRing
            }

            if timer.mode == .countdown && !timer.hasStarted {
                // − and + step from the time that's set (not from a separate number).
                HStack(spacing: 14) {
                    stepButton("minus", by: -1)
                    Text("\(timer.minutes) min")
                        .font(.headline.monospacedDigit())
                        .frame(minWidth: 80)
                    stepButton("plus", by: 1)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(presets, id: \.self) { preset in
                        Button("\(preset)") { timer.setMinutes(preset) }
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 40, minHeight: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(timer.minutes == preset ? Theme.accent.opacity(0.18) : Theme.inset)
                            )
                            .buttonStyle(.plain)
                    }
                }
            }

            controls

            if timer.mode == .stopwatch && !timer.laps.isEmpty {
                LapList(timer: timer)
            }

            if let activity = activity {
                Divider()
                TimerStats(activity: activity, pageID: pageID)
            }

            Toggle("When time's up, offer to mark it with ChatGPT", isOn: $timer.offerMarking)
                .font(.footnote)
        }
        .padding(22)
        .frame(maxWidth: 340)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func stepButton(_ symbol: String, by step: Int) -> some View {
        Button {
            timer.setMinutes(timer.minutes + step)
        } label: {
            Image(systemName: symbol)
                .font(.headline)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.inset))
        }
        .buttonStyle(.plain)
        .disabled(step < 0 ? timer.minutes <= 1 : timer.minutes >= StudyTimer.maxMinutes)
        .accessibilityLabel(step < 0 ? "One minute less" : "One minute more")
    }

    private var runningRing: some View {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: timer.mode == .countdown ? 1 - timer.progress : (timer.isRunning ? 1 : 0))
                    .stroke(
                        AngularGradient(colors: [Theme.accent, Theme.success, Theme.accent], center: .center),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: timer.progress)
                VStack(spacing: 4) {
                    Text(timer.display)
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    Text(timer.isRunning ? "Focus" : (timer.hasStarted ? "Paused" : "Ready"))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)
                }
            }
            .frame(width: 190, height: 190)
    }

    private var controls: some View {
            HStack(spacing: 12) {
                Button {
                    timer.isRunning ? timer.pause() : timer.start()
                } label: {
                    Label(timer.isRunning ? "Pause" : (timer.hasStarted ? "Resume" : "Start"),
                          systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Theme.action))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)

                if timer.mode == .stopwatch && timer.hasStarted {
                    Button {
                        timer.lap()
                    } label: {
                        Image(systemName: "flag.fill")
                            .font(.headline)
                            .frame(width: 46, height: 46)
                            .background(Circle().fill(Theme.inset))
                    }
                    .buttonStyle(.plain)
                    .disabled(!timer.isRunning)
                    .accessibilityLabel("Lap")
                }

                if timer.hasStarted {
                    Button {
                        timer.reset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.headline)
                            .frame(width: 46, height: 46)
                            .background(Circle().fill(Theme.inset))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset")
                }
            }
    }
}

/// A round dial for the countdown: drag the knob round to set the minutes. Once round is an
/// hour; keep going round for longer (up to 3 hours). Clicks every 5 minutes.
struct TimerDial: View {
    @Binding var minutes: Int
    /// Whole hours already wound on while dragging (the knob only shows the minutes past them).
    @State private var turns = 0
    @State private var lastAngle: Double?
    private let feedback = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let radius = size / 2 - 16
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            ZStack {
                track(size: size, radius: radius)
                knob
                    .offset(x: radius * CGFloat(sin(knobAngle)), y: -radius * CGFloat(cos(knobAngle)))
                VStack(spacing: 0) {
                    Text("\(minutes)")
                        .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                    Text(minutes == 1 ? "minute" : "minutes")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .textCase(.uppercase)
                }
            }
            .frame(width: size, height: size)
            .position(center)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in drag(to: value.location, center: center) }
                    .onEnded { _ in lastAngle = nil }
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Countdown length")
        .accessibilityValue("\(minutes) minutes")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: minutes = min(StudyTimer.maxMinutes, minutes + 1)
            case .decrement: minutes = max(1, minutes - 1)
            @unknown default: break
            }
        }
    }

    private var fraction: Double { Double(minutes % 60) / 60 }
    private var knobAngle: Double { fraction * 2 * .pi }

    private func track(size: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 14)
            if minutes >= 60 {
                // Each full hour: the ring filled in a lighter shade.
                Circle()
                    .stroke(Theme.accent.opacity(0.3), lineWidth: 14)
            }
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
            ForEach(0..<12) { index in
                Capsule()
                    .fill(Color.primary.opacity(index % 3 == 0 ? 0.35 : 0.18))
                    .frame(width: 2, height: index % 3 == 0 ? 9 : 5)
                    .offset(y: -(radius - 18))
                    .rotationEffect(.degrees(Double(index) * 30))
            }
        }
        .frame(width: size, height: size)
    }

    private var knob: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 28, height: 28)
            .overlay(Circle().stroke(Theme.accent, lineWidth: 3))
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
    }

    private func drag(to point: CGPoint, center: CGPoint) {
        // 0 at the top, going clockwise.
        var angle = Double(atan2(point.x - center.x, center.y - point.y))
        if angle < 0 { angle += 2 * .pi }
        if let last = lastAngle {
            // Past the top: another hour on, or one off.
            if last > 1.5 * .pi && angle < 0.5 * .pi { turns += 1 }
            if last < 0.5 * .pi && angle > 1.5 * .pi { turns -= 1 }
        } else {
            turns = minutes / 60
            feedback.prepare()
        }
        lastAngle = angle
        let maxTurns = StudyTimer.maxMinutes / 60
        turns = min(max(turns, 0), maxTurns)
        let value = min(max(turns * 60 + Int((angle / (2 * .pi) * 60).rounded()), 1), StudyTimer.maxMinutes)
        guard value != minutes else { return }
        if value / 5 != minutes / 5 { feedback.selectionChanged() }
        minutes = value
    }
}

/// Stopwatch laps, newest first: the running lap, then each finished one with the total so far.
/// The fastest lap is green and the slowest red (from three laps on).
struct LapList: View {
    @ObservedObject var timer: StudyTimer

    var body: some View {
        let ends = timer.laps
        let durations = ends.enumerated().map { index, end in end - (index == 0 ? 0 : ends[index - 1]) }
        let fastest = durations.count >= 3 ? durations.min() : nil
        let slowest = durations.count >= 3 ? durations.max() : nil
        ScrollView {
            VStack(spacing: 0) {
                row("Lap \(ends.count + 1)", StudyTimer.clock(timer.currentLap), total: timer.display, color: .primary)
                ForEach(Array(durations.enumerated()).reversed(), id: \.offset) { index, duration in
                    Divider()
                    row("Lap \(index + 1)", StudyTimer.clock(duration), total: StudyTimer.clock(ends[index]),
                        color: duration == fastest ? .green : (duration == slowest ? .red : .primary))
                }
            }
        }
        .frame(maxHeight: 170)
    }

    private func row(_ name: String, _ time: String, total: String, color: Color) -> some View {
        HStack {
            Text(name)
                .font(.subheadline)
                .foregroundColor(color)
            Spacer()
            Text(time)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundColor(color)
            Text(total)
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 7)
    }
}

/// Study time in the open note (counted from real engagement – see EngagementTracker).
struct TimerStats: View {
    @ObservedObject var activity: ActivityStore
    let pageID: UUID?

    var body: some View {
        VStack(spacing: 8) {
            statRow("This page", seconds: pageID.map { activity.seconds(for: $0) } ?? 0, symbol: "doc")
            statRow("This note today", seconds: activity.todaySeconds, symbol: "sun.max")
            statRow("This note, all time", seconds: activity.totalSeconds, symbol: "books.vertical")
            Divider()
            // AFK adds up too: the note open with nothing happening.
            statRow("AFK on this page", seconds: pageID.map { activity.awaySeconds(for: $0) } ?? 0, symbol: "moon.zzz", away: true)
            statRow("AFK in this note today", seconds: activity.todayAwaySeconds, symbol: "moon.zzz", away: true)
            statRow("AFK in this note, all time", seconds: activity.totalAwaySeconds, symbol: "moon.zzz.fill", away: true)
        }
    }

    private func statRow(_ title: String, seconds: Double, symbol: String, away: Bool = false) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.subheadline)
            Spacer()
            Text(ActivityStore.format(seconds))
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .foregroundColor(away ? Color.red.opacity(0.88) : nil)
    }
}

/// The running timer in the library, so it never disappears when you leave a note.
struct LibraryTimerChip: View {
    @ObservedObject var timer: StudyTimer
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showPanel = false

    var body: some View {
        if timer.hasStarted {
            Button {
                showPanel = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: timer.isRunning ? "timer" : "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                    if sizeClass != .compact {
                        Text(timer.display)
                            .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    }
                }
                .foregroundColor(timer.isRunning ? .white : Theme.accent)
                .padding(.horizontal, sizeClass == .compact ? 10 : 14)
                .frame(minWidth: 44, minHeight: 44)
                .background(Capsule().fill(timer.isRunning ? Theme.action : Theme.accent.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Study timer \(timer.display)")
            .popover(isPresented: $showPanel) {
                TimerPanel(timer: timer, activity: nil, pageID: nil)
            }
        }
    }
}
