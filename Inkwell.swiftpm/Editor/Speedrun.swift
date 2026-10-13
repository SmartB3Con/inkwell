import SwiftUI
import PDFKit

// MARK: - Model

/// Speedrun: work through a paper at a pace (marks per minute). Each page's time is up once,
/// at that pace, you'd have done every mark up to the end of it; then the page is vaulted
/// (locked) for a while. Time saved on one page carries over to the next.
struct Speedrun: Codable, Equatable {
    struct PageMarks: Codable, Equatable {
        var page: UUID
        var marks: Int
    }

    var started: Date
    var marksPerMinute: Double
    /// Every page, in order, with its marks (0: never vaulted, e.g. the cover).
    var pages: [PageMarks]
    /// How long a page stays vaulted once its time is up.
    var vaultMinutes: Int

    init(started: Date, marksPerMinute: Double, pages: [PageMarks], vaultMinutes: Int) {
        self.started = started
        self.marksPerMinute = marksPerMinute
        self.pages = pages
        self.vaultMinutes = vaultMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case started, marksPerMinute, pages, vaultMinutes
    }

    /// Anything missing reads as an empty run (which ends straight away) rather than losing the note.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        started = (try? c.decodeIfPresent(Date.self, forKey: .started)) ?? .distantPast
        marksPerMinute = max(0.05, (try? c.decodeIfPresent(Double.self, forKey: .marksPerMinute)) ?? 1)
        pages = (try? c.decodeIfPresent([PageMarks].self, forKey: .pages)) ?? []
        vaultMinutes = (try? c.decodeIfPresent(Int.self, forKey: .vaultMinutes)) ?? 60
    }

    var totalMarks: Int { pages.reduce(0) { $0 + $1.marks } }

    /// When each page with marks runs out of time.
    var deadlines: [UUID: Date] {
        var done = 0
        var result: [UUID: Date] = [:]
        for entry in pages {
            done += entry.marks
            guard entry.marks > 0 else { continue }
            result[entry.page] = started.addingTimeInterval(Double(done) / marksPerMinute * 60)
        }
        return result
    }

    /// The pages locked right now.
    func vaulted(at now: Date) -> Set<UUID> {
        let hold = Double(vaultMinutes) * 60
        return Set(deadlines.filter { now >= $0.value && now < $0.value.addingTimeInterval(hold) }.map { $0.key })
    }

    /// When a vaulted page opens again.
    func opens(_ page: UUID) -> Date? {
        deadlines[page].map { $0.addingTimeInterval(Double(vaultMinutes) * 60) }
    }

    /// When the last page opens again (the run is over).
    var end: Date {
        (deadlines.values.max() ?? started).addingTimeInterval(Double(vaultMinutes) * 60)
    }

    /// "1 h 15 min", "37 min 30 s".
    static func length(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if rest > 0 && minutes < 10 { return "\(minutes) min \(rest) s" }
        return "\(minutes) min"
    }
}

// MARK: - Top bar

/// The speedrun in the top bar: a button to set one up; while it's on, the time left on the
/// page you're on (red once it's vaulted) and the unlock button.
struct SpeedrunBarItem: View {
    @ObservedObject var session: NoteSession
    @ObservedObject var chrome: EditorChrome
    @State private var showSetup = false
    @State private var confirmUnlock = false

    var body: some View {
        if let run = session.meta.speedrun {
            HStack(spacing: 2) {
                Button {
                    showSetup = true
                } label: {
                    pill(run)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showSetup) {
                    SpeedrunStatusView(session: session)
                }
                Button {
                    confirmUnlock = true
                } label: {
                    Image(systemName: "lock.open.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.red)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Unlock the vault")
                .confirmationDialog("Unlock every page and end the speedrun?", isPresented: $confirmUnlock, titleVisibility: .visible) {
                    Button("Unlock and End", role: .destructive) { session.endSpeedrun() }
                    Button("Keep Going", role: .cancel) {}
                }
            }
        } else {
            Button {
                showSetup = true
            } label: {
                Image(systemName: "bolt.circle")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Speedrun")
            .popover(isPresented: $showSetup) {
                SpeedrunSetupView(session: session) { showSetup = false }
            }
        }
    }

    private func pill(_ run: Speedrun) -> some View {
        let page = chrome.currentPageIndex < session.meta.pages.count ? session.meta.pages[chrome.currentPageIndex].id : nil
        let now = session.speedrunClock
        let vaulted = page.map { session.vaultedPages.contains($0) } ?? false
        // The page you're on, or the next one with marks.
        let due = page.flatMap { run.deadlines[$0] }.flatMap { $0 > now ? $0 : nil }
            ?? run.deadlines.values.filter { $0 > now }.min()
        let left = due.map { $0.timeIntervalSince(now) } ?? 0
        let color: Color = vaulted ? .red : (left < 30 ? .orange : Theme.accent)
        return HStack(spacing: 5) {
            Image(systemName: vaulted ? "lock.fill" : "bolt.fill")
                .font(.system(size: 12, weight: .bold))
            Text(vaulted ? "P\(chrome.currentPageIndex + 1) vaulted" : StudyTimer.clock(left))
                .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
        }
        .foregroundColor(color)
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(Capsule().fill(color.opacity(0.12)).frame(height: 32))
        .accessibilityLabel(vaulted ? "This page is vaulted" : "Speedrun: \(ActivityStore.format(left)) left on this page")
    }
}

// MARK: - Setting one up

/// Marks per page (read from the paper, and changeable), the pace and how long pages stay
/// vaulted, then Start.
struct SpeedrunSetupView: View {
    @ObservedObject var session: NoteSession
    let onStart: () -> Void

    @State private var marks: [Int] = []
    @State private var reading = true
    @State private var paperTotal: Int?
    @AppStorage("Inkwell.speedrun.pace") private var pace = 1.0
    @AppStorage("Inkwell.speedrun.vault") private var vaultMinutes = 60

    private var total: Int { marks.reduce(0, +) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Speedrun", systemImage: "bolt.fill")
                    .font(.headline)
                Text("Each page locks (vaults) once its time is up at your pace. Time you save on a page carries over to the next.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Pace").font(.subheadline.weight(.semibold))
                Spacer()
                stepper(String(format: "%g", pace) + (pace == 1 ? " mark / min" : " marks / min"),
                        minus: { pace = max(0.25, pace - 0.25) }, plus: { pace = min(10, pace + 0.25) })
            }

            HStack {
                Text("Vault for").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Vault for", selection: $vaultMinutes) {
                    Text("15 min").tag(15)
                    Text("30 min").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                }
                .pickerStyle(.menu)
            }

            Divider()

            if reading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Counting the marks on each page…").font(.subheadline).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                pageList
                summary
            }

            Button {
                start()
            } label: {
                Label("Start Speedrun", systemImage: "bolt.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .disabled(reading || total == 0)
        }
        .padding(20)
        .frame(width: 360)
        .task { await readMarks() }
    }

    private var pageList: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(marks.indices, id: \.self) { index in
                    HStack {
                        Text("Page \(index + 1)")
                            .font(.subheadline)
                            .foregroundColor(marks[index] == 0 ? .secondary : .primary)
                        Spacer()
                        stepper(marks[index] == 1 ? "1 mark" : "\(marks[index]) marks",
                                minus: { marks[index] = max(0, marks[index] - 1) },
                                plus: { marks[index] = min(99, marks[index] + 1) })
                    }
                }
            }
        }
        .frame(maxHeight: 220)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(total) marks · \(Speedrun.length(Double(total) / pace * 60))")
                .font(.subheadline.weight(.semibold))
            if let paper = paperTotal {
                Text(paper == total ? "Matches the paper (\(paper) marks)." : "The paper says \(paper) marks: check the pages above.")
                    .font(.caption)
                    .foregroundColor(paper == total ? Theme.success : .orange)
            } else if total == 0 {
                Text("No marks found: add them with + on each page.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func stepper(_ label: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button(action: minus) {
                Image(systemName: "minus").font(.caption.weight(.bold)).frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.inset))
            }
            .buttonStyle(.plain)
            Text(label)
                .font(.subheadline.monospacedDigit())
                .frame(minWidth: 96)
            Button(action: plus) {
                Image(systemName: "plus").font(.caption.weight(.bold)).frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.inset))
            }
            .buttonStyle(.plain)
        }
    }

    private func readMarks() async {
        let counted = await session.countMarks()
        marks = counted.perPage
        paperTotal = counted.paperTotal
        reading = false
    }

    private func start() {
        let pages = session.meta.pages.enumerated().map { index, page in
            Speedrun.PageMarks(page: page.id, marks: index < marks.count ? marks[index] : 0)
        }
        session.startSpeedrun(Speedrun(started: Date(), marksPerMinute: pace, pages: pages, vaultMinutes: vaultMinutes))
        onStart()
    }
}

/// While a speedrun is on: each page's time, and which are vaulted.
struct SpeedrunStatusView: View {
    @ObservedObject var session: NoteSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let run = session.meta.speedrun {
                Label("Speedrun · \(paceText(run.marksPerMinute))", systemImage: "bolt.fill")
                    .font(.headline)
                let now = session.speedrunClock
                let deadlines = run.deadlines
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Array(run.pages.enumerated()), id: \.offset) { index, entry in
                            row(index: index, entry: entry, due: deadlines[entry.page], now: now, run: run)
                        }
                    }
                }
                .frame(maxHeight: 280)
                Text("Pages open again \(run.vaultMinutes) min after they're vaulted, or tap the red unlock in the top bar.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func paceText(_ pace: Double) -> String {
        String(format: "%g", pace) + (pace == 1 ? " mark a minute" : " marks a minute")
    }

    private func row(index: Int, entry: Speedrun.PageMarks, due: Date?, now: Date, run: Speedrun) -> some View {
        let vaulted = session.vaultedPages.contains(entry.page)
        let status: String
        let color: Color
        if entry.marks == 0 {
            status = "no marks"
            color = .secondary
        } else if vaulted {
            status = "vaulted · opens " + (run.opens(entry.page)?.formatted(date: .omitted, time: .shortened) ?? "")
            color = .red
        } else if let due = due, due > now {
            status = StudyTimer.clock(due.timeIntervalSince(now)) + " left"
            color = due.timeIntervalSince(now) < 30 ? .orange : .primary
        } else {
            status = "open again"
            color = Theme.success
        }
        return HStack {
            Text("Page \(index + 1)").font(.subheadline)
            Text(entry.marks == 1 ? "1 mark" : "\(entry.marks) marks")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(status)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundColor(color)
        }
    }
}
