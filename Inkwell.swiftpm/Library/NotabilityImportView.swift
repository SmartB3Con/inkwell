import SwiftUI
import UniformTypeIdentifiers

/// Library → Import → Import from Notability: its auto-backup folder (Dropbox, iCloud Drive,
/// Google Drive…) with .note files – or PDFs – folder by folder.
struct NotabilityImportView: View {
    @ObservedObject var store: NoteStore
    /// Pick single PDF files instead (the normal importer).
    let onPickFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showFolderPicker = false
    @State private var progress: (step: String, done: Int, total: Int)?
    @State private var result: NoteStore.FolderImportResult?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Your Notability notes come over as real Inkwell notes: your handwriting and highlighter stay ink you can erase, move and keep writing with, on the same paper or PDF pages, with pictures and text boxes where you put them. Handwriting is read so search finds it.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    step(1, "Back up Notability",
                         "Notability › Settings › Auto-backup › pick Dropbox, iCloud Drive or Google Drive, with the file format Note. It makes a “Notability” folder with a folder for each subject (in its divider). PDF backups work too.\n\nOr: in Notability's library, select notes › Share/Export › Note › Save to Files.")

                    step(2, "Choose that folder here",
                         "Pick the “Notability” folder (in Files, Dropbox shows up under Locations). Each folder becomes a subject, and a folder around it a divider – just like in Notability. Notes keep their names and dates; two notes with the same name in different folders stay two notes.\n\nRun it again whenever you like: notes already here are skipped, a note that changed in Notability is updated (the old version stays in Version History), and when Notability kept older copies of a note, the newest one is used.")

                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("Choose a Folder…", systemImage: "folder.badge.plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(Theme.accent))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(progress != nil)

                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onPickFiles() }
                    } label: {
                        Text("Or pick single .note or PDF files…")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(progress != nil)

                    if let progress = progress {
                        VStack(spacing: 8) {
                            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            Text(progress.total == 0 ? "Looking for notes…" : "\(progress.step) \(progress.done) of \(progress.total)…")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let result = result {
                        resultView(result)
                    }
                }
                .padding(22)
            }
            .navigationTitle("Import from Notability")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(progress != nil)
                }
            }
        }
        .interactiveDismissDisabled(progress != nil)
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { picked in
            guard case .success(let urls) = picked, let url = urls.first else { return }
            result = nil
            progress = ("Looking in", 0, 0)
            Task { @MainActor in
                let outcome = await store.importFolder(url) { step, done, total in
                    progress = (step, done, total)
                }
                progress = nil
                result = outcome
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.accent))
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resultView(_ result: NoteStore.FolderImportResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(result.notes == 1 ? "Imported 1 note" : "Imported \(result.notes) notes",
                  systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundColor(.green)
            if result.updated > 0 {
                Text(result.updated == 1 ? "1 note had changed in Notability and was updated." : "\(result.updated) notes had changed in Notability and were updated.")
            }
            if result.subjects > 0 {
                Text(result.subjects == 1 ? "1 new subject made." : "\(result.subjects) new subjects made.")
            }
            if result.alreadyHere > 0 {
                Text(result.alreadyHere == 1 ? "1 was already up to date in Inkwell." : "\(result.alreadyHere) were already up to date in Inkwell.")
            }
            if result.olderCopies > 0 {
                Text(result.olderCopies == 1 ? "1 older backup copy of a note was skipped (the newest copy was used)." : "\(result.olderCopies) older backup copies of notes were skipped (the newest copy of each was used).")
            }
            if result.bundlesOnly > 0 {
                Text(result.bundlesOnly == 1 ? "1 .ntb file had no .note copy next to it, so it was skipped." : "\(result.bundlesOnly) .ntb files had no .note copy next to them, so they were skipped.")
            }
            if !result.leftOut.isEmpty {
                Text("Not brought over (Inkwell doesn't have them): " + result.leftOut.joined(separator: ", ") + ".")
                    .foregroundColor(.secondary)
            }
            if !result.failed.isEmpty {
                Text("Couldn't read: " + result.failed.joined(separator: ", "))
                    .foregroundColor(.red)
            }
            if result.notes > 0 {
                Text("Handwriting is being read in the background – search finds it in a few minutes.")
                    .foregroundColor(.secondary)
            }
        }
        .font(.subheadline)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemBackground)))
    }
}
