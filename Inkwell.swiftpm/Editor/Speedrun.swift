import SwiftUI
import PDFKit

// MARK: - Top bar

/// The speedrun in the top bar: a button to set one up; while it's on, the time left on the
/// page you're on (red once it's vaulted) and the unlock button.
struct SpeedrunBarItem: View {
    @ObservedObject var session: NoteSession
    @ObservedObject var chrome: EditorChrome
    @ObservedObject private var activity: ActivityStore
    @State private var showSetup = false
    @State private var confirmUnlock = false

    init(session: NoteSession, chrome: EditorChrome) {
        self.session = session
        self.chrome = chrome
        self.activity = session.activity
    }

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
        // Like the page timer: the page the time is going to while it's counting, else the one on screen.
        let tracker = session.tracker
        let onScreen = chrome.currentPageIndex < session.meta.pages.count ? session.meta.pages[chrome.currentPageIndex].id : nil
        let page = (tracker.isLive ? tracker.pageID : nil) ?? onScreen
        let number = page.flatMap { id in session.meta.pages.firstIndex { $0.id == id } }.map { $0 + 1 }
            ?? chrome.currentPageIndex + 1
        let entry = page.flatMap { run.entry(for: $0) }
        let vaulted = page.map { session.vaultedPages.contains($0) } ?? false
        let left = entry.flatMap { run.left($0, pageSeconds: session.pageSeconds($0.page)) }
        let counting = tracker.isLive && tracker.pageID == page
        let text: String
        let symbol: String
        let color: Color
        if vaulted {
            text = "P\(number) vaulted"
            symbol = "lock.fill"
            color = .red
        } else if let left = left {
            text = "P\(number) " + StudyTimer.clock(left)
            symbol = counting ? "bolt.fill" : "pause.fill"
            color = left < 30 ? .orange : Theme.accent
        } else if entry?.vaulted != nil {
            text = "P\(number) done"
            symbol = "checkmark"
            color = Theme.success
        } else {
            text = "P\(number) not timed"
            symbol = "bolt.slash"
            color = .secondary
        }
        return HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
            Text(text)
                .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
        }
        .foregroundColor(color)
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(Capsule().fill(color.opacity(0.12)).frame(height: 32))
        .accessibilityLabel(vaulted ? "Page \(number) is vaulted"
            : left.map { "Speedrun: \(ActivityStore.format($0)) left on page \(number)" } ?? "Speedrun: page \(number) isn't timed")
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
                Text("Each page gets its own time: its marks at your pace. Only time spent on that page counts (its page timer, top left), and once it's used up the page locks (vaults).")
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
            Text("Pages with no marks (the cover, extra answer space) aren't timed. Add marks with + to time one.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
    @ObservedObject private var activity: ActivityStore

    init(session: NoteSession) {
        self.session = session
        self.activity = session.activity
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let run = session.meta.speedrun {
                Label("Speedrun · \(paceText(run.marksPerMinute))", systemImage: "bolt.fill")
                    .font(.headline)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Array(run.pages.enumerated()), id: \.offset) { index, entry in
                            row(index: index, entry: entry, run: run)
                        }
                    }
                }
                .frame(maxHeight: 280)
                Text("Only time spent on a page counts (its page timer, top left), so another page's time isn't touched while you're here. A page that's used up its time locks, and opens again \(run.vaultMinutes) min later; or tap the red unlock in the top bar.")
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

    private func row(index: Int, entry: Speedrun.PageMarks, run: Speedrun) -> some View {
        let vaulted = session.vaultedPages.contains(entry.page)
        let status: String
        let color: Color
        if entry.marks == 0 {
            status = "not timed"
            color = .secondary
        } else if vaulted {
            status = "vaulted · opens " + (run.opens(entry.page)?.formatted(date: .omitted, time: .shortened) ?? "")
            color = .red
        } else if let left = run.left(entry, pageSeconds: session.pageSeconds(entry.page)) {
            status = StudyTimer.clock(left) + " of " + StudyTimer.clock(run.allowance(entry))
            color = left < 30 ? .orange : .primary
        } else {
            status = "done · open again"
            color = Theme.success
        }
        return HStack {
            Text("Page \(index + 1)").font(.subheadline)
            Text(entry.marks == 0 ? "" : (entry.marks == 1 ? "1 mark" : "\(entry.marks) marks"))
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(status)
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundColor(color)
        }
    }
}
