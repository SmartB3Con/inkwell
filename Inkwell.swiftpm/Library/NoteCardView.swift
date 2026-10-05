import SwiftUI

/// Grid card: page thumbnail, title, date and subject colour.
struct NoteCardView: View {
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta

    private var folder: Folder? {
        guard let id = note.folderID else { return nil }
        return store.folders.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            thumbnail

            VStack(alignment: .leading, spacing: 3) {
                Text(note.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let folder = folder {
                        Circle()
                            .fill(Theme.folderColor(folder.colorIndex))
                            .frame(width: 7, height: 7)
                    }
                    Text(note.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var thumbnail: some View {
        Color.white
            .aspectRatio(0.77, contentMode: .fit)
            .overlay(alignment: .top) {
                if let image = store.thumbnail(for: note) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundColor(Color(.tertiaryLabel))
                        .frame(maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if note.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Circle().fill(Color.orange))
                        .padding(7)
                }
            }
            .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// List row: small thumbnail, title, date, subject.
struct NoteRowView: View {
    @EnvironmentObject private var store: NoteStore
    let note: NoteMeta

    private var folder: Folder? {
        guard let id = note.folderID else { return nil }
        return store.folders.first { $0.id == id }
    }

    var body: some View {
        HStack(spacing: 14) {
            Color.white
                .frame(width: 44, height: 57)
                .overlay(alignment: .top) {
                    if let image = store.thumbnail(for: note) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.black.opacity(0.1), lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.title).font(.body.weight(.semibold)).lineLimit(1)
                    if note.isFavorite {
                        Image(systemName: "star.fill").font(.caption).foregroundColor(.orange)
                    }
                }
                Text(note.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            if let folder = folder {
                Text(folder.name)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundColor(Theme.folderColor(folder.colorIndex))
                    .background(Capsule().fill(Theme.folderColor(folder.colorIndex).opacity(0.14)))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
