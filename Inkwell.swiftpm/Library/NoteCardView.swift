import SwiftUI

/// Grid card: the first page as a notebook with a subject-coloured spine, pages peeking out
/// behind it when the note has more than one, and a serif title underneath.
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
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if note.pages.count > 1 {
                    pageShape
                        .fill(Theme.surface)
                        .overlay(pageShape.stroke(Color.black.opacity(0.06), lineWidth: 1))
                        .rotationEffect(.degrees(2))
                        .offset(x: 5, y: 3)
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }
                cover
            }
            .aspectRatio(0.77, contentMode: .fit)

            VStack(alignment: .leading, spacing: 5) {
                Text(note.title)
                    .font(Theme.TypeScale.noteTitle)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    if let folder = folder {
                        Text(folder.name.uppercased())
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .tracking(0.5)
                            .foregroundColor(spine)
                            .lineLimit(1)
                        Circle()
                            .fill(Color.secondary.opacity(0.5))
                            .frame(width: 3, height: 3)
                    }
                    Text(note.modifiedAt.formatted(.relative(presentation: .named)))
                        .font(Theme.TypeScale.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if let hit = hit, hit.snippet != nil, let query = query {
                    SearchSnippetView(hit: hit, query: query)
                }
            }
            .padding(.horizontal, 2)
        }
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
                    .frame(width: 9)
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
                        .foregroundColor(Theme.warmAccent)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                        .offset(y: -3)
                        .padding(.trailing, 12)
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
            .shadow(color: Theme.shadow, radius: 10, y: 4)
            .contentShape(pageShape)
    }
}

/// List row: a paper strip with the subject colour down its edge.
struct NoteRowView: View {
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta
    var hit: SearchHit? = nil
    var query: SearchQuery? = nil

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
                    Text(note.title)
                        .font(Theme.TypeScale.noteTitle)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if note.isFavorite {
                        Image(systemName: "bookmark.fill").font(.caption).foregroundColor(Theme.warmAccent)
                    }
                }
                Text("\(note.modifiedAt.formatted(.relative(presentation: .named))) · \(note.pages.count == 1 ? "1 page" : "\(note.pages.count) pages")")
                    .font(Theme.TypeScale.caption)
                    .lineLimit(1)
                    .foregroundColor(.secondary)
                if let hit = hit, hit.snippet != nil, let query = query {
                    SearchSnippetView(hit: hit, query: query, lineLimit: 1)
                }
            }

            Spacer()

            if let folder = folder {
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
        .accessibilityLabel("\(hit.source.label) on page \(hit.page + 1): \(hit.snippet ?? "")")
    }

    private var pageLabel: Text {
        Text("p.\(hit.page + 1)  ")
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
