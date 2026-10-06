import SwiftUI
import UniformTypeIdentifiers

/// Library → Import → Import from Notability. Notability's own .note files can't be read by
/// other apps, so notes come over as PDFs (its auto-backup or export), folder by folder.
struct NotabilityImportView: View {
    @ObservedObject var store: NoteStore
    /// Pick single PDF files instead (the normal importer).
    let onPickFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showFolderPicker = false
    @State private var progress: (done: Int, total: Int)?
    @State private var result: NoteStore.FolderImportResult?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Your Notability notes come over as PDFs: every page, with your handwriting, highlights and images exactly as they look. You can keep writing on them in Inkwell, and their handwriting is read so search finds it.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    step(1, "Get your notes out of Notability as PDFs",
                         "Either: Notability › Settings › Auto-backup › choose iCloud Drive and set the file format to PDF. It makes a “Notability” folder with a folder for each subject.\n\nOr: in Notability's library, select notes › Share/Export › PDF › Save to Files, into a folder in iCloud Drive or On My iPad.")

                    step(2, "Choose that folder here",
                         "Pick the “Notability” backup folder (or any folder of PDFs). Each folder becomes a subject – a folder inside a folder becomes a divider with that subject in it. Notes keep their names and dates, and notes you've already brought over are skipped, so you can run it again later.")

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
                        Text("Or pick individual PDF files…")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(progress != nil)

                    if let progress = progress {
                        VStack(spacing: 8) {
                            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            Text("Importing \(progress.done) of \(progress.total)…")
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
            progress = (0, 0)
            Task { @MainActor in
                let outcome = await store.importFolder(url) { done, total in
                    progress = (done, total)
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
            if result.subjects > 0 {
                Text(result.subjects == 1 ? "1 new subject made." : "\(result.subjects) new subjects made.")
            }
            if result.alreadyHere > 0 {
                Text("\(result.alreadyHere) were already in Inkwell, so they were skipped.")
            }
            if result.notabilityFiles > 0 {
                Text("\(result.notabilityFiles) Notability .note files were skipped – only Notability can open those. Set the backup format to PDF (step 1) and import again.")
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
