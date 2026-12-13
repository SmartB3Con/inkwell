import SwiftUI

/// "Today", "Yesterday", "Mon", "3 Oct", "Oct 2025" – how long ago something was touched.
enum TouchedCaption {
    static func text(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day ?? 99
        if days >= 0 && days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).year())
    }
}

/// Study time across the library: a month calendar (darker = more study), what you studied on
/// a day, and time per subject. Time comes from real engagement (see EngagementTracker).
struct StudyCalendarView: View {
    @ObservedObject var store: NoteStore
    let onOpen: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var month = StudyCalendarView.startOfMonth(Date())
    @State private var selectedDay = ActivityStore.dayKey(Date())
    @State private var todayKey = ActivityStore.dayKey(Date())
    @State private var subjectScope = 0   // 0 = this month, 1 = all time

    private var calendar: Calendar { Calendar.current }

    private static func startOfMonth(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    /// Seconds per day across every note.
    private var dayTotals: [String: Double] {
        var totals: [String: Double] = [:]
        for summary in store.study.values {
            for (day, seconds) in summary.days { totals[day, default: 0] += seconds }
        }
        return totals
    }

    private func keys(in interval: DateInterval) -> Set<String> {
        var keys = Set<String>()
        var day = interval.start
        while day < interval.end {
            keys.insert(ActivityStore.dayKey(day))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return keys
    }

    private func total(_ totals: [String: Double], in interval: DateInterval?) -> Double {
        guard let interval = interval else { return 0 }
        let wanted = keys(in: interval)
        return totals.filter { wanted.contains($0.key) }.values.reduce(0, +)
    }

    var body: some View {
        let totals = dayTotals
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    summaryCards(totals)
                    monthCard(totals)
                    dayCard
                    subjectsCard
                    Text("Study time only counts while you're actually engaging with a note: writing, touching or scrolling the page, or hovering the Pencil over it. Pauses to think or read count once you carry on; longer breaks don't.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(LibraryPalette.paper.ignoresSafeArea())
            .navigationTitle("Study Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { store.refreshStudyStats() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            todayKey = ActivityStore.dayKey(Date())
        }
    }

    // MARK: Totals

    private func summaryCards(_ totals: [String: Double]) -> some View {
        let today = totals[todayKey] ?? 0
        let week = total(totals, in: calendar.dateInterval(of: .weekOfYear, for: Date()))
        let thisMonth = total(totals, in: calendar.dateInterval(of: .month, for: Date()))
        let allTime = totals.values.reduce(0, +)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12)], spacing: 12) {
            statCard("Today", today, symbol: "sun.max.fill", tint: Theme.warmAccent)
            statCard("This Week", week, symbol: "calendar", tint: Theme.accent)
            statCard("This Month", thisMonth, symbol: "calendar.circle.fill", tint: Theme.folderColor(4))
            statCard("All Time", allTime, symbol: "books.vertical.fill", tint: Theme.success)
        }
    }

    private func statCard(_ title: String, _ seconds: Double, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.bottom, 4)
            Text(ActivityStore.format(seconds))
                .font(Theme.TypeScale.metric)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Theme.surface)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: Theme.shadow, radius: 10, y: 3)
    }

    // MARK: Month

    private func monthCard(_ totals: [String: Double]) -> some View {
        let interval = calendar.dateInterval(of: .month, for: month) ?? DateInterval(start: month, duration: 86400 * 30)
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let offset = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        let monthKeys = (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
        let busiest = max(1, monthKeys.map { totals[ActivityStore.dayKey($0)] ?? 0 }.max() ?? 1)
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        let isCurrentMonth = calendar.isDate(month, equalTo: Date(), toGranularity: .month)

        return VStack(spacing: 14) {
            HStack {
                Button {
                    shiftMonth(-1)
                } label: {
                    Image(systemName: "chevron.left").font(.headline)
                        .frame(width: 44, height: 44)
                        .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.inset))
                }
                Spacer()
                VStack(spacing: 2) {
                    Text(month.formatted(.dateTime.month(.wide).year()))
                        .font(Theme.TypeScale.heading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(ActivityStore.format(total(totals, in: interval)) + " this month")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    shiftMonth(1)
                } label: {
                    Image(systemName: "chevron.right").font(.headline)
                        .frame(width: 44, height: 44)
                        .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.inset))
                }
                .disabled(isCurrentMonth)
            }

            ViewThatFits(in: .horizontal) {
                monthGrid(monthKeys, offset: offset, weekdays: ordered, totals: totals, busiest: busiest)
                ScrollView(.horizontal, showsIndicators: true) {
                    monthGrid(monthKeys, offset: offset, weekdays: ordered, totals: totals, busiest: busiest)
                        .frame(width: 344)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .background(card)
    }

    private func monthGrid(_ days: [Date], offset: Int, weekdays: [String], totals: [String: Double], busiest: Double) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
            ForEach(0..<7, id: \.self) { index in
                Text(weekdays[index])
                    .font(Theme.TypeScale.caption)
                    .foregroundColor(.secondary)
            }
            ForEach(0..<offset, id: \.self) { _ in
                Color.clear.frame(height: 50)
            }
            ForEach(days, id: \.self) { day in
                dayCell(day, seconds: totals[ActivityStore.dayKey(day)] ?? 0, busiest: busiest)
            }
        }
        .frame(minWidth: 344)
    }

    private func shiftMonth(_ step: Int) {
        if let next = calendar.date(byAdding: .month, value: step, to: month) {
            month = Self.startOfMonth(next)
        }
    }

    private func dayCell(_ day: Date, seconds: Double, busiest: Double) -> some View {
        let key = ActivityStore.dayKey(day)
        let selected = key == selectedDay
        let today = calendar.isDateInToday(day)
        let strength = seconds > 0 ? 0.18 + 0.72 * min(1, seconds / busiest) : 0
        return Button {
            selectedDay = key
        } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 14, weight: today ? .heavy : .semibold, design: .rounded))
                Text(seconds >= 60 ? ActivityStore.short(seconds) : " ")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .opacity(0.85)
            }
            .foregroundColor(strength > 0.5 ? .white : .primary)
            .frame(minWidth: 44, maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .fill(seconds > 0 ? Theme.action.opacity(strength) : Theme.inset.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .stroke(selected ? Color.primary : (today ? Theme.accent : Color.clear), lineWidth: selected ? 2 : 1.5)
            )
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: A day

    private var dayCard: some View {
        let date = ActivityStore.date(fromDayKey: selectedDay) ?? Date()
        let worked = store.notes.compactMap { note -> (NoteMeta, Double)? in
            guard let seconds = store.study[note.id]?.days[selectedDay], seconds >= 1 else { return nil }
            return (note, seconds)
        }
        .sorted { $0.1 > $1.1 }
        let total = worked.reduce(0) { $0 + $1.1 }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(Theme.TypeScale.heading)
                Spacer()
                Text(ActivityStore.format(total))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundColor(.secondary)
            }
            if worked.isEmpty {
                Text("No study on this day.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(worked, id: \.0.id) { note, seconds in
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onOpen(note.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(subjectColor(note.folderID))
                                .frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(note.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(subjectName(note.folderID))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(ActivityStore.format(seconds))
                                .font(.subheadline.monospacedDigit())
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(card)
    }

    // MARK: Subjects

    private var subjectsCard: some View {
        let monthKeys = keys(in: calendar.dateInterval(of: .month, for: month) ?? DateInterval())
        var bySubject: [UUID?: Double] = [:]
        for note in store.notes {
            guard let summary = store.study[note.id] else { continue }
            let seconds = subjectScope == 1
                ? summary.total
                : summary.days.filter { monthKeys.contains($0.key) }.values.reduce(0, +)
            if seconds >= 1 { bySubject[note.folderID, default: 0] += seconds }
        }
        let rows = bySubject.sorted { $0.value > $1.value }
        let most = max(1, rows.first?.value ?? 1)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text("By Subject")
                    .font(Theme.TypeScale.heading)
                Picker("Range", selection: $subjectScope) {
                    Text(month.formatted(.dateTime.month(.wide))).tag(0)
                    Text("All Time").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 280, minHeight: 44)
            }
            if rows.isEmpty {
                Text("Nothing studied yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            ForEach(rows, id: \.key) { folderID, seconds in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(subjectName(folderID))
                            .font(.subheadline.weight(.semibold))
                        if let divider = dividerName(folderID) {
                            Text(divider)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(ActivityStore.format(seconds))
                            .font(.subheadline.monospacedDigit())
                    }
                    GeometryReader { proxy in
                        Capsule()
                            .fill(subjectColor(folderID))
                            .frame(width: max(6, proxy.size.width * seconds / most))
                    }
                    .frame(height: 8)
                }
            }
        }
        .padding(18)
        .background(card)
    }

    private func subjectName(_ folderID: UUID?) -> String {
        guard let id = folderID else { return "Unfiled" }
        return store.folders.first { $0.id == id }?.name ?? "Unfiled"
    }

    private func dividerName(_ folderID: UUID?) -> String? {
        guard let id = folderID, let dividerID = store.folders.first(where: { $0.id == id })?.dividerID else { return nil }
        let path = store.dividerPath(dividerID).map(\.name)
        return path.isEmpty ? nil : path.joined(separator: " \u{203A} ")
    }

    private func subjectColor(_ folderID: UUID?) -> Color {
        guard let id = folderID, let folder = store.folders.first(where: { $0.id == id }) else { return Color(white: 0.6) }
        return Theme.folderColor(folder.colorIndex)
    }
}

/// Note → Info in the library.
struct LibraryNoteInfo: View {
    let note: NoteMeta
    @ObservedObject var store: NoteStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let study = store.study[note.id] ?? StudySummary()
        NavigationStack {
            Form {
                Section {
                    row("Created", note.createdAt.formatted(date: .long, time: .shortened))
                    row("Last modified", note.modifiedAt.formatted(date: .long, time: .shortened))
                    row("Last touched", store.lastTouched(note).formatted(date: .long, time: .shortened))
                    row("Pages", "\(note.pages.count)")
                    row("Subject", store.subjectPath(note.folderID))
                    if let tag = note.tag {
                        row("Tag", tag.kind.title + (tag.details.isEmpty ? "" : " · " + tag.details))
                    }
                    if let progress = store.progress[note.id] {
                        row("Written on", "\(progress.written) of \(progress.pages) pages")
                    }
                    if let done = note.completed {
                        row("Completed", done.formatted(date: .long, time: .shortened))
                    }
                    if let origin = note.origin {
                        row("Imported from", origin.summary)
                        if !origin.fileName.isEmpty { row("File", origin.fileName) }
                        row("Imported", origin.date.formatted(date: .long, time: .shortened))
                    }
                }
                Section("Study Time") {
                    row("Total", ActivityStore.format(study.total))
                    row("Today", ActivityStore.format(study.days[ActivityStore.dayKey(Date())] ?? 0))
                    row("Days studied", "\(study.days.values.filter { $0 >= 60 }.count)")
                }
            }
            .navigationTitle(note.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
