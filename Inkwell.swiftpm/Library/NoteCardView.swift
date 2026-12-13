import SwiftUI

/// How far along a note is, for the label on its card.
enum NoteStatus {
    case new, notStarted, barelyStarted

    /// nil: complete, or well under way.
    static func of(_ note: NoteMeta, in store: NoteStore) -> NoteStatus? {
        guard note.completed == nil, let progress = store.progress[note.id] else { return nil }
        if progress.written == 0 { return store.isNew(note) ? .new : .notStarted }
        return progress.fraction < 0.25 ? .barelyStarted : nil
    }

    var title: String {
        switch self {
        case .new: return "New"
        case .notStarted: return "Not started"
        case .barelyStarted: return "Barely started"
        }
    }

    var color: Color {
        switch self {
        case .new: return Theme.action
        case .notStarted: return Color(red: 0.86, green: 0.42, blue: 0.1)
        case .barelyStarted: return Color(red: 0.78, green: 0.58, blue: 0.05)
        }
    }

    var label: some View {
        Text(title.uppercased())
            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
            .tracking(0.4)
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(color))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    }
}

/// How much of a note you've written in: fills as its pages get writing on them; full and
/// green with a tick once you mark it complete.
struct NoteProgressRing: View {
    let fraction: Double
    let complete: Bool
    var size: CGFloat = 30

    static let doneGreen = Color(red: 0.16, green: 0.68, blue: 0.33)

    var body: some View {
        ZStack {
            Circle().fill(complete ? Self.doneGreen : Color.white)
            Circle().stroke(Color.black.opacity(complete ? 0 : 0.1), lineWidth: 3)
            if !complete {
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, fraction)))
                    .stroke(Theme.action, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((fraction * 100).rounded()))")
                    .font(.system(size: size * 0.32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(Color(white: 0.2))
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .heavy))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: complete)
    }
}

/// The ring on a card: tap it to mark the note complete (or not).
struct NoteProgressButton: View {
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta

    var body: some View {
        let fraction = store.progress[note.id]?.fraction ?? 0
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.setCompleted(note.id, note.completed == nil)
        } label: {
            NoteProgressRing(fraction: fraction, complete: note.completed != nil)
                .padding(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note.completed == nil ? "\(Int((fraction * 100).rounded())) percent written" : "Complete")
        .accessibilityHint(note.completed == nil ? "Marks the note complete" : "Marks the note not complete")
    }
}

/// "HW", "Ex · p. 112 · Ex 4C · Q 1–5": the note's tag.
struct NoteTagChip: View {
    let tag: NoteTag
    var showDetails = true

    var body: some View {
        let color = Color(UIColor(hex: tag.kind.colorHex))
        HStack(spacing: 4) {
            Text(tag.kind.short)
                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(color))
            if showDetails && !tag.details.isEmpty {
                Text(tag.details)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(color)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tag.kind.title + (tag.details.isEmpty ? "" : ", " + tag.details))
    }
}

/// The preview, title and search context stay together as a single tappable card.
struct NoteCardView: View {
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta
    /// Set while searching: the line that matched.
    var hit: SearchHit? = nil
    var query: SearchQuery? = nil

    private var folder: Folder? {
        guard let id = note.folderID else { return nil }
        return store.folders.first { $0.id == id }
    }

    private var spine: Color {
        folder.map { Theme.folderColor($0.colorIndex) } ?? Color(white: 0.7)
    }

    private let pageShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            cover
                .aspectRatio(0.90, contentMode: .fit)

            VStack(alignment: .leading, spacing: 6) {
                if let tag = note.tag {
                    NoteTagChip(tag: tag)
                }
                Text(note.title)
                    .font(Theme.TypeScale.noteTitle)
                    .foregroundColor(.primary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                    if let folder {
                        Circle().fill(spine).frame(width: 7, height: 7)
                        Text(folder.name)
                            .font(Theme.TypeScale.caption)
                            .foregroundColor(spine)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    Text(note.modifiedAt.formatted(.relative(presentation: .named)))
                        .font(Theme.TypeScale.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if let origin = note.origin {
                    Label(origin.place, systemImage: origin.symbol)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("Imported from " + origin.summary)
                }
                if let hit = hit, hit.snippet != nil, let query = query {
                    SearchSnippetView(hit: hit, query: query)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 5)
        }
        .padding(9)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var cover: some View {
        Color.white
            .overlay(alignment: .top) {
                if let image = store.thumbnail(for: note) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 30, weight: .light))
                        .foregroundColor(Color(white: 0.8))
                        .frame(maxHeight: .infinity)
                }
            }
            .overlay(alignment: .leading) {
                LinearGradient(colors: [spine, spine.opacity(0.82)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 5)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color.black.opacity(0.15)).frame(width: 1)
                    }
            }
            .clipShape(pageShape)
            .overlay(pageShape.stroke(Color.black.opacity(0.07), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if note.isFavorite {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.orange)
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                        .offset(y: -1)
                        .padding(.trailing, 12)
                }
            }
            .overlay(alignment: .topLeading) {
                // Next to the ring (which sits over the card, see LibraryView).
                if let status = NoteStatus.of(note, in: store) {
                    status.label
                        .lineLimit(1)
                        .minimumScaleFactor(0.70)
                        .padding(.leading, 44)
                        .padding(.trailing, note.isFavorite ? 34 : 6)
                        .padding(.top, 13)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if note.pages.count > 1 {
                    Text("\(note.pages.count) pages")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(8)
                }
            }
            .contentShape(pageShape)
    }
}

/// List row: a paper strip with the subject colour down its edge.
struct NoteRowView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta
    var hit: SearchHit? = nil
    var query: SearchQuery? = nil

    /// "2 days ago · 4 pages · Ex p. 112 · from Dropbox".
    private var rowCaption: String {
        var parts = [note.modifiedAt.formatted(.relative(presentation: .named)),
                     note.pages.count == 1 ? "1 page" : "\(note.pages.count) pages"]
        if let details = note.tag?.details, !details.isEmpty { parts.append(details) }
        if let origin = note.origin { parts.append("from " + origin.place) }
        return parts.joined(separator: " · ")
    }

    private var folder: Folder? {
        guard let id = note.folderID else { return nil }
        return store.folders.first { $0.id == id }
    }

    private var spine: Color {
        folder.map { Theme.folderColor($0.colorIndex) } ?? Color(white: 0.7)
    }

    var body: some View {
        HStack(spacing: 14) {
            Color.white
                .frame(width: 46, height: 60)
                .overlay(alignment: .top) {
                    if let image = store.thumbnail(for: note) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.black.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let tag = note.tag {
                        NoteTagChip(tag: tag, showDetails: false)
                    }
                    Text(note.title)
                        .font(Theme.TypeScale.noteTitle)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if note.isFavorite {
                        Image(systemName: "bookmark.fill").font(.caption).foregroundColor(Theme.warmAccent)
                    }
                    if let status = NoteStatus.of(note, in: store) {
                        status.label
                    }
                }
                Text(rowCaption)
                    .font(Theme.TypeScale.caption)
                    .lineLimit(1)
                    .foregroundColor(.secondary)
                if let hit = hit, hit.snippet != nil, let query = query {
                    SearchSnippetView(hit: hit, query: query, lineLimit: 1)
                }
            }

            Spacer()

            NoteProgressRing(fraction: store.progress[note.id]?.fraction ?? 0, complete: note.completed != nil, size: 26)

            if let folder = folder, sizeClass != .compact {
                Text(folder.name)
                    .font(Theme.TypeScale.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundColor(spine)
                    .background(Capsule().fill(spine.opacity(0.14)))
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color.secondary.opacity(0.6))
        }
        .padding(.vertical, 10)
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LibraryPalette.card)
        )
        .overlay(alignment: .leading) {
            UnevenSpine(color: spine)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: Theme.shadow, radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// The line a search was found in (handwriting, typed or PDF text), with the matching words in bold.
struct SearchSnippetView: View {
    let hit: SearchHit
    let query: SearchQuery
    var lineLimit = 2

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: hit.source.symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(Theme.accent)
            (pageLabel + highlighted)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.08)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hit.source == .file ? "Filename \(hit.snippet ?? "")" : "\(hit.source.label) on page \(hit.page + 1): \(hit.snippet ?? "")")
    }

    private var pageLabel: Text {
        Text(hit.source == .file ? "File  " : "p.\(hit.page + 1)  ")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundColor(Theme.accent)
    }

    private var highlighted: Text {
        var result: Text?
        for piece in (hit.snippet ?? "").split(separator: " ", omittingEmptySubsequences: true) {
            let word = String(piece)
            let text = query.matches(word: SearchQuery.normalize(word))
                ? Text(word).bold().foregroundColor(.primary)
                : Text(word)
            if let previous = result {
                result = previous + Text(" ") + text
            } else {
                result = text
            }
        }
        return result ?? Text("")
    }
}

/// The coloured strip down the left edge of a list row.
private struct UnevenSpine: View {
    let color: Color

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(width: 5)
    }
}
