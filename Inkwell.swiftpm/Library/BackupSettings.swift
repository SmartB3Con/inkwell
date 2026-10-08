import SwiftUI
import UniformTypeIdentifiers

/// Settings → Keep Your Notes Safe: a backup folder (iCloud Drive), restore, and a .zip of everything.
struct BackupSection: View {
    @ObservedObject var backup = BackupManager.shared
    @State private var showPicker = false
    @State private var purpose: Purpose = .backupFolder
    @State private var archive: ShareItem?

    private enum Purpose {
        case backupFolder, restore
    }

    var body: some View {
        Section {
            if let name = backup.folderName {
                HStack {
                    Label("Backing up to", systemImage: "icloud.and.arrow.up")
                    Spacer()
                    Text("\(name) › \(BackupManager.folderName)")
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Toggle("Back Up Automatically", isOn: $backup.automatic)
                Button {
                    backup.backUp(force: true)
                } label: {
                    HStack {
                        Label("Back Up Now", systemImage: "arrow.clockwise.icloud")
                        Spacer()
                        if backup.isWorking {
                            ProgressView()
                        } else if let last = backup.lastBackup {
                            Text(last.formatted(date: .abbreviated, time: .shortened))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .disabled(backup.isWorking)
                Button("Change Backup Folder…") { pick(.backupFolder) }
            } else {
                Button {
                    pick(.backupFolder)
                } label: {
                    Label("Choose a Backup Folder…", systemImage: "folder.badge.plus")
                }
            }

            Button {
                pick(.restore)
            } label: {
                Label("Restore from a Backup…", systemImage: "arrow.down.doc")
            }
            .disabled(backup.isWorking)
            if let progress = backup.progress {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(progress)
                        .foregroundColor(.secondary)
                }
            }

            Button {
                backup.exportArchive { url in
                    if let url = url { archive = ShareItem(urls: [url]) }
                    else { backup.message = "Couldn't make the archive." }
                }
            } label: {
                Label("Export Everything (.zip)", systemImage: "archivebox")
            }
            .disabled(backup.isWorking)
        } header: {
            Text("Keep Your Notes Safe")
        } footer: {
            Text("Your notes live inside Inkwell on this iPad. Installing an update over the top keeps them – never delete the app to update it. Pick a folder in iCloud Drive and every new or changed note is copied there when you close it and when you leave the app. On a new iPad, install Inkwell and tap Restore from a Backup. Restore also brings over Notability notes: pick their backup folder (Dropbox, iCloud Drive…). Your notes are also in the Files app: On My iPad › Inkwell. Build \(BuildInfo.label).")
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            switch purpose {
            case .backupFolder: backup.chooseFolder(url)
            case .restore: backup.restore(from: url)
            }
        }
        .sheet(item: $archive) { item in
            ShareSheet(items: item.urls)
        }
        .alert("Backup", isPresented: Binding(get: { backup.message != nil }, set: { if !$0 { backup.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(backup.message ?? "")
        }
    }

    private func pick(_ purpose: Purpose) {
        self.purpose = purpose
        showPicker = true
    }
}
