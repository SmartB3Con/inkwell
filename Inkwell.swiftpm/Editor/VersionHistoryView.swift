import SwiftUI

/// Browse earlier versions of the note and bring one back (or keep both).
struct VersionHistoryView: View {
    let session: NoteSession
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [NoteVersion] = []
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var pendingRestore: NoteVersion?
    @State private var savedMessage: String?

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM"
        return formatter
    }()

    private var grouped: [(String, [NoteVersion])] {
        var groups: [(String, [NoteVersion])] = []
        for version in versions {
            let day = Self.dayFormatter.string(from: version.date)
            if let index = groups.firstIndex(where: { $0.0 == day }) {
                groups[index].1.append(version)
            } else {
                groups.append((day, [version]))
            }
        }
        return groups
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Version History")
                        .font(.system(size: 26, weight: .bold, design: .serif))
                    Text("Saved automatically every 15 minutes of work and whenever you close the note. Kept for 30 days.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color(.tertiarySystemFill)))
                }
            }
            .padding(22)

            Button {
                session.saveVersionNow()
                reload()
                savedMessage = "Version saved"
            } label: {
                Label(savedMessage ?? "Save a Version Now", systemImage: savedMessage == nil ? "clock.badge.checkmark" : "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.accent.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .foregroundColor(Theme.accent)
            .padding(.horizontal, 22)

            if versions.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 44))
                        .foregroundColor(.secondary)
                    Text("No versions yet")
                        .font(.headline)
                    Text("Keep writing – the first one is saved soon.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(grouped, id: \.0) { day, items in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(day.uppercased())
                                    .font(.caption.weight(.heavy))
                                    .tracking(1.2)
                                    .foregroundColor(.secondary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                                    ForEach(items) { version in
                                        card(version)
                                    }
                                }
                            }
                        }
                    }
                    .padding(22)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .onAppear(perform: reload)
        .confirmationDialog(
            "Restore this version?",
            isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
            titleVisibility: .visible,
            presenting: pendingRestore
        ) { version in
            Button("Restore (current note is saved as a version first)") {
                session.restore(version)
                dismiss()
            }
            Button("Restore as a Separate Note") {
                session.store.restoreAsCopy(version, of: session.meta)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func card(_ version: NoteVersion) -> some View {
        Button {
            pendingRestore = version
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.white
                    .aspectRatio(0.77, contentMode: .fit)
                    .overlay(alignment: .top) {
                        if let image = thumbnails[version.id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.black.opacity(0.08)))
                    .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
                Text(version.date.formatted(date: .omitted, time: .shortened))
                    .font(.headline)
                Text(version.pageCount == 1 ? "1 page" : "\(version.pageCount) pages")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(.plain)
        .task {
            if thumbnails[version.id] == nil {
                let image = await Task.detached(priority: .utility) {
                    VersionStore.thumbnail(of: version, width: 180)
                }.value
                await MainActor.run { thumbnails[version.id] = image }
            }
        }
    }

    private func reload() {
        versions = session.versions()
    }
}
