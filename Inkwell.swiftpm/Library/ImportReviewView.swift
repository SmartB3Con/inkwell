import SwiftUI

/// After importing a file: which subject it goes in, and Open Note. A past paper is already
/// filed under its unit (it says so); change it with the subject menu.
struct ImportReviewView: View {
    @ObservedObject var store: NoteStore
    let items: [ImportedNote]
    let onOpen: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newSubjectFor: UUID?
    @State private var newSubjectName = ""

    private var title: String {
        items.count == 1 ? "Imported" : "Imported \(items.count) Files"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Text("Choose the subject for each one.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(items) { item in
                        if let note = store.notes.first(where: { $0.id == item.id }) {
                            row(note, reason: item.reason)
                        }
                    }
                }
                .padding(20)
            }
            .background(LibraryPalette.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if items.count == 1, let id = items.first?.id {
                    openButton(id)
                }
            }
            .alert("New Subject", isPresented: Binding(get: { newSubjectFor != nil }, set: { if !$0 { newSubjectFor = nil } })) {
                TextField("Name", text: $newSubjectName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { createSubject() }
            }
        }
    }

    private func openButton(_ id: UUID) -> some View {
        Button {
            onOpen(id)
        } label: {
            Label("Open Note", systemImage: "arrow.up.forward.app")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private func row(_ note: NoteMeta, reason: String?) -> some View {
        HStack(spacing: 14) {
            thumbnail(note)
            VStack(alignment: .leading, spacing: 8) {
                Text(note.title)
                    .font(Theme.TypeScale.noteTitle)
                    .lineLimit(2)
                Menu {
                    subjectMenu(note)
                } label: {
                    subjectLabel(note)
                }
                .accessibilityLabel("Subject: \(store.subjectPath(note.folderID))")
                if let reason = reason {
                    Label("Filed by the \(reason)", systemImage: "sparkles")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 8)
            if items.count > 1 {
                Button("Open") { onOpen(note.id) }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Theme.surfaceRadius, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: Theme.shadow, radius: 8, y: 3)
        )
    }

    private func subjectLabel(_ note: NoteMeta) -> some View {
        HStack(spacing: 6) {
            Image(systemName: note.folderID == nil ? "tray" : "book.closed.fill")
            Text(store.subjectPath(note.folderID))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundColor(Theme.accent)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(Capsule().fill(Theme.inset))
    }

    @ViewBuilder
    private func subjectMenu(_ note: NoteMeta) -> some View {
        Button {
            store.move(note.id, to: nil)
        } label: {
            checked("Unfiled", note.folderID == nil)
        }
        ForEach(sortedSubjects) { folder in
            Button {
                store.move(note.id, to: folder.id)
            } label: {
                checked(store.subjectPath(folder.id), note.folderID == folder.id)
            }
        }
        Divider()
        Button {
            newSubjectName = ""
            newSubjectFor = note.id
        } label: {
            Label("New Subject…", systemImage: "plus")
        }
    }

    private var sortedSubjects: [Folder] {
        store.folders.sorted {
            store.subjectPath($0.id).localizedStandardCompare(store.subjectPath($1.id)) == .orderedAscending
        }
    }

    @ViewBuilder
    private func checked(_ title: String, _ on: Bool) -> some View {
        if on {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func thumbnail(_ note: NoteMeta) -> some View {
        Group {
            if let image = store.thumbnail(for: note) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.secondarySystemFill)
            }
        }
        .frame(width: 54, height: 70)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border))
    }

    /// A new subject (in the same divider as the note's current one), with the note in it.
    private func createSubject() {
        guard let id = newSubjectFor else { return }
        let divider = store.notes.first { $0.id == id }?.folderID
            .flatMap { folderID in store.folders.first { $0.id == folderID }?.dividerID }
        if let folder = store.addFolder(named: newSubjectName, dividerID: divider) {
            store.move(id, to: folder.id)
        }
        newSubjectFor = nil
    }
}
