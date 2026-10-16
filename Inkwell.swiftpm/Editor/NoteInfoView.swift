import SwiftUI

/// Tap the note's title: rename it and see when it was made and last changed.
struct NoteInfoView: View {
    let session: NoteSession
    let onVersions: () -> Void
    let onReplay: () -> Void
    @State private var title = ""

    private var subjectName: String? {
        guard let id = session.meta.folderID else { return nil }
        return session.store.folders.first { $0.id == id }?.name
    }

    private var lastModified: Date {
        let library = session.store.notes.first { $0.id == session.meta.id }?.modifiedAt ?? .distantPast
        return max(session.meta.modifiedAt, library, session.lastEdited ?? .distantPast)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Title", text: $title)
                .font(.system(size: 22, weight: .bold, design: .serif))
                .submitLabel(.done)
                .onSubmit { session.rename(to: title) }

            VStack(spacing: 10) {
                row("calendar.badge.plus", "Created", session.meta.createdAt)
                row("pencil.line", "Last modified", lastModified)
                row("doc.on.doc", "Pages", "\(session.meta.pages.count)")
                if let subject = subjectName {
                    row("folder", "Subject", subject)
                }
                if let tag = session.meta.tag {
                    row("tag", "Tag", tag.kind.title, detail: tag.details.isEmpty ? nil : tag.details)
                }
                if let origin = session.meta.origin {
                    row(origin.symbol, "Imported from", origin.summary,
                        detail: [origin.fileName, origin.date.formatted(date: .abbreviated, time: .shortened)]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                }
                row("clock", "Study time",
                    ActivityStore.format(session.activity.totalSeconds) + " · today " + ActivityStore.format(session.activity.todaySeconds))
                row("moon.zzz", "AFK time",
                    ActivityStore.format(session.activity.totalAwaySeconds) + " · today " + ActivityStore.format(session.activity.todayAwaySeconds))
            }

            Divider()

            HStack(spacing: 10) {
                Button(action: onVersions) {
                    Label("Version History", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                Button(action: onReplay) {
                    Label("Replay Page", systemImage: "play.rectangle")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .font(.footnote.weight(.semibold))

            Text("Inkwell build \(BuildInfo.label)")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { title = session.meta.title }
        .onDisappear { session.rename(to: title) }
    }

    private func row(_ symbol: String, _ label: String, _ date: Date) -> some View {
        row(symbol, label, date.formatted(date: .long, time: .shortened),
            detail: RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date()))
    }

    private func row(_ symbol: String, _ label: String, _ value: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(label, systemImage: symbol)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 1) {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.trailing)
                if let detail = detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

/// Red, next to the page time: how long you've been away (nothing written, touched or scrolled).
struct AwayClock: View {
    /// Seconds since 2001.
    let since: Double

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            let away = max(0, context.date.timeIntervalSinceReferenceDate - since)
            HStack(spacing: 3) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("AFK " + StudyTimer.clock(away))
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
            }
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.red.opacity(0.88)))
            .accessibilityLabel("Away for \(ActivityStore.format(away))")
        }
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

/// Top-left of the editor: how long you've studied the page you're on, live.
/// The dot is green while it's counting.
struct PageTimeBadge: View {
    let session: NoteSession
    @ObservedObject var chrome: EditorChrome
    @ObservedObject var activity: ActivityStore
    @ObservedObject var tracker: EngagementTracker
    @State private var showDetails = false

    var body: some View {
        // While it's counting, show the page the time is going to; otherwise the page on screen.
        let pageID = (tracker.isLive ? tracker.pageID : nil) ?? session.currentPageID
        let seconds = pageID.map { activity.seconds(for: $0) } ?? 0
        let number = pageID.flatMap { id in session.meta.pages.firstIndex { $0.id == id } }.map { $0 + 1 }
            ?? chrome.currentPageIndex + 1
        Button {
            showDetails = true
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(tracker.isLive ? Theme.success : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text("P\(number)")
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(.secondary)
                Text(StudyTimer.clock(seconds))
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                if !tracker.isLive, let since = tracker.idleSince {
                    AwayClock(since: since)
                }
            }
            .foregroundColor(.primary)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .background(Capsule().fill(Theme.inset.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Time on page \(number): \(ActivityStore.format(seconds))")
        .popover(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Page \(number)")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Text(ActivityStore.format(seconds))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                TimerStats(activity: activity, pageID: pageID)
                Divider()
                Text("Counts while you're actually studying: writing, touching or scrolling the page, or hovering the Pencil over it. A pause to think or read still counts once you carry on (up to 3 minutes, or 5 on PDF pages). Longer breaks, leaving the note and switching apps don't count.\n\nAFK (red) adds up the rest of the time the note was open: longer breaks after their first 30 seconds, and the wait before you left the note.\n\nEach page's time keeps adding up for good – closing the note, leaving the app or a new day never resets it. Only “This note today” starts again each day.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .frame(width: 320)
        }
    }
}
