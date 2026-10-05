import SwiftUI
import AudioToolbox

/// Countdown / stopwatch that lives inside a note.
final class StudyTimer: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case countdown, stopwatch

        var id: String { rawValue }
        var title: String { self == .countdown ? "Countdown" : "Stopwatch" }
    }

    @Published var mode: Mode = .countdown
    @Published var duration: TimeInterval = 25 * 60
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isRunning = false
    /// Set when a countdown reaches zero.
    @Published var finished = false
    @Published var offerMarking = true

    /// When this run was first started – used to find the pages you worked on.
    private(set) var startedAt: Date?
    private var resumedAt: Date?
    private var accumulated: TimeInterval = 0
    private var ticker: Timer?

    var hasStarted: Bool { startedAt != nil }
    var remaining: TimeInterval { max(0, duration - elapsed) }
    var progress: Double { mode == .countdown ? min(1, elapsed / max(duration, 1)) : 0 }
    var display: String { Self.clock(mode == .countdown ? remaining : elapsed) }

    func start() {
        if startedAt == nil { startedAt = Date() }
        resumedAt = Date()
        isRunning = true
        finished = false
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func pause() {
        bank()
        isRunning = false
        ticker?.invalidate()
    }

    func reset() {
        ticker?.invalidate()
        isRunning = false
        elapsed = 0
        accumulated = 0
        startedAt = nil
        resumedAt = nil
        finished = false
    }

    func setMinutes(_ minutes: Int) {
        reset()
        mode = .countdown
        duration = TimeInterval(max(1, minutes) * 60)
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
            finished = true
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

/// "Eraser" / "Pen" bubble after a Pencil double-tap or squeeze.
struct PencilToastView: View {
    @ObservedObject var tools: ToolState

    var body: some View {
        Group {
            if let tool = tools.pencilToast {
                Label(tool.title, systemImage: tool.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.black.opacity(0.78)))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: tools.pencilToast)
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
            .frame(height: 32)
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
    @ObservedObject var activity: ActivityStore
    let pageID: UUID?
    @State private var customMinutes = 30

    private let presets = [5, 10, 15, 25, 45, 60]

    var body: some View {
        VStack(spacing: 18) {
            Picker("Mode", selection: $timer.mode) {
                ForEach(StudyTimer.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(timer.hasStarted)

            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: timer.mode == .countdown ? 1 - timer.progress : (timer.isRunning ? 1 : 0))
                    .stroke(
                        AngularGradient(colors: [Theme.accent, Color(red: 0.55, green: 0.36, blue: 0.96), Theme.accent], center: .center),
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

            if timer.mode == .countdown && !timer.hasStarted {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { minutes in
                        Button("\(minutes)") { timer.setMinutes(minutes) }
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 40, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Int(timer.duration / 60) == minutes ? Theme.accent.opacity(0.18) : Color(.secondarySystemFill))
                            )
                            .buttonStyle(.plain)
                    }
                }
                Stepper("Custom: \(customMinutes) min", value: $customMinutes, in: 1...240) { _ in
                    timer.setMinutes(customMinutes)
                }
                .font(.subheadline)
            }

            HStack(spacing: 12) {
                Button {
                    timer.isRunning ? timer.pause() : timer.start()
                } label: {
                    Label(timer.isRunning ? "Pause" : (timer.hasStarted ? "Resume" : "Start"),
                          systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(Theme.accent))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)

                if timer.hasStarted {
                    Button {
                        timer.reset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.headline)
                            .frame(width: 46, height: 46)
                            .background(Circle().fill(Color(.secondarySystemFill)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset")
                }
            }

            Divider()

            VStack(spacing: 8) {
                statRow("This page", seconds: pageID.map { activity.seconds(for: $0) } ?? 0, symbol: "doc")
                statRow("Whole note", seconds: activity.totalSeconds, symbol: "books.vertical")
            }

            Toggle("When time's up, offer to mark it with ChatGPT", isOn: $timer.offerMarking)
                .font(.footnote)
        }
        .padding(22)
        .frame(width: 340)
    }

    private func statRow(_ title: String, seconds: Double, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.subheadline)
            Spacer()
            Text(ActivityStore.format(seconds))
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }
}
