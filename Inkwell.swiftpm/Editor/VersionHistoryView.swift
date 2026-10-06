import SwiftUI
import PDFKit

// MARK: - Side pane

/// Version history as a side pane. Tap a version to look through it page by page (shown over
/// the note) – nothing changes until you choose Restore or Restore as Separate Note.
struct VersionHistoryPane: View {
    @ObservedObject var session: NoteSession
    let onClose: () -> Void
    @State private var versions: [NoteVersion] = []
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var justSaved = false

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
            HStack(spacing: 6) {
                Text("Versions")
                    .font(.subheadline.weight(.semibold))
                Text("\(versions.count)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color(.tertiarySystemFill)))
                }
                .accessibilityLabel("Hide versions")
            }
            .padding(.horizontal, 12)
            .frame(height: 46)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Saved every 15 minutes of work and when you close the note. Kept for 30 days. Tap one to look through it.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Button {
                        session.saveVersionNow()
                        reload()
                        justSaved = true
                    } label: {
                        Label(justSaved ? "Version Saved" : "Save a Version Now",
                              systemImage: justSaved ? "checkmark.circle.fill" : "clock.badge.checkmark")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Theme.accent)

                    currentRow

                    ForEach(grouped, id: \.0) { day, items in
                        Text(day.uppercased())
                            .font(.caption2.weight(.heavy))
                            .tracking(1)
                            .foregroundColor(.secondary)
                            .padding(.top, 6)
                        ForEach(items) { version in
                            row(version)
                        }
                    }

                    if versions.isEmpty {
                        Text("No earlier versions yet – keep writing and the first one is saved soon.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .padding(.top, 8)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 250)
        .background(Color(.secondarySystemBackground))
        .onAppear(perform: reload)
    }

    /// Back to the note as it is now.
    private var currentRow: some View {
        let selected = session.previewVersion == nil
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { session.previewVersion = nil }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.fill")
                    .font(.system(size: 20))
                    .foregroundColor(Theme.accent)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.1)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Current Note")
                        .font(.subheadline.weight(.semibold))
                    Text("Now")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(rowBackground(selected))
        }
        .buttonStyle(.plain)
    }

    private func row(_ version: NoteVersion) -> some View {
        let selected = session.previewVersion?.id == version.id
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { session.previewVersion = version }
        } label: {
            HStack(spacing: 10) {
                Color.white
                    .frame(width: 46, height: 60)
                    .overlay(alignment: .top) {
                        if let image = thumbnails[version.id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.black.opacity(0.1)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(version.date.formatted(date: .omitted, time: .shortened))
                        .font(.subheadline.weight(.semibold))
                    Text(version.pageCount == 1 ? "1 page" : "\(version.pageCount) pages")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "eye.fill")
                        .font(.caption)
                        .foregroundColor(Theme.accent)
                }
            }
            .padding(8)
            .background(rowBackground(selected))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                session.restore(version)
            } label: {
                Label("Restore", systemImage: "clock.arrow.circlepath")
            }
            Button {
                session.store.restoreAsCopy(version, of: session.meta)
            } label: {
                Label("Restore as Separate Note", systemImage: "plus.square.on.square")
            }
        }
        .task {
            guard thumbnails[version.id] == nil else { return }
            let image = await Task.detached(priority: .utility) {
                VersionStore.thumbnail(of: version, width: 92)
            }.value
            await MainActor.run { thumbnails[version.id] = image }
        }
    }

    private func rowBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? Theme.accent.opacity(0.14) : Color(.systemBackground))
    }

    private func reload() {
        versions = session.versions()
    }
}

// MARK: - Looking through an old version

/// Renders an old version's pages one by one, off the main thread.
final class VersionPreviewModel: ObservableObject {
    let version: NoteVersion
    @Published private(set) var pageCount = 0
    @Published private(set) var images: [Int: UIImage] = [:]
    /// Height ÷ width for each page (so the layout doesn't jump while pages render).
    @Published private(set) var ratios: [Int: CGFloat] = [:]

    // Only touched on `queue`.
    private var document: PDFDocument?
    private var meta: NoteMeta?
    private let queue = DispatchQueue(label: "inkwell.version-preview", qos: .userInitiated)
    private var requested = Set<Int>()

    init(version: NoteVersion) {
        self.version = version
        let paths = NotePaths(dir: version.url)
        queue.async { [weak self] in
            let meta = (try? Data(contentsOf: paths.meta)).flatMap { try? NoteJSON.decoder.decode(NoteMeta.self, from: $0) }
            let document = PDFDocument(url: paths.pdf)
            let count = min(meta?.pages.count ?? 0, document?.pageCount ?? 0)
            var ratios: [Int: CGFloat] = [:]
            for index in 0..<count {
                if let page = document?.page(at: index) {
                    let rect = NoteExporter.pageRect(page)
                    ratios[index] = rect.height / max(rect.width, 1)
                }
            }
            guard let self = self else { return }
            self.document = document
            self.meta = meta
            DispatchQueue.main.async {
                self.ratios = ratios
                self.pageCount = count
            }
        }
    }

    func load(_ index: Int, width: CGFloat) {
        guard !requested.contains(index) else { return }
        requested.insert(index)
        let paths = NotePaths(dir: version.url)
        queue.async { [weak self] in
            guard let self = self, let document = self.document, let meta = self.meta,
                  index < meta.pages.count, let page = document.page(at: index) else { return }
            let pageID = meta.pages[index].id
            let image = NoteExporter.thumbnail(
                page: page,
                strokes: InkStorage.load(pageID: pageID, paths: paths),
                objects: meta.objects.filter { $0.pageID == pageID },
                paths: paths,
                width: width
            )
            DispatchQueue.main.async { self.images[index] = image }
        }
    }

    /// Frees a page that scrolled away (keeps memory flat in long notes).
    func unload(_ index: Int) {
        requested.remove(index)
        images[index] = nil
    }
}

/// An old version shown over the note, with the two ways to bring it back.
struct VersionPreview: View {
    @ObservedObject var session: NoteSession
    @StateObject private var model: VersionPreviewModel
    @State private var confirmRestore = false

    init(session: NoteSession, version: NoteVersion) {
        self.session = session
        _model = StateObject(wrappedValue: VersionPreviewModel(version: version))
    }

    private var version: NoteVersion { model.version }

    var body: some View {
        VStack(spacing: 0) {
            banner
            Divider()
            GeometryReader { proxy in
                let width = max(200, min(proxy.size.width - 48, 900))
                ScrollView {
                    LazyVStack(spacing: 18) {
                        ForEach(0..<model.pageCount, id: \.self) { index in
                            page(index, width: width)
                        }
                    }
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Color(Theme.canvasBackground))
        .confirmationDialog("Restore this version?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restore") { session.restore(version) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The note goes back to how it was at \(version.date.formatted(date: .abbreviated, time: .shortened)). The note as it is now is saved as a version first, so you can always come back to it.")
        }
    }

    private var banner: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                heading
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                heading
                HStack(spacing: 8) { buttons }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Earlier version · read only")
                    .font(.caption.weight(.heavy))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Text(version.date.formatted(date: .complete, time: .shortened))
                    .font(.headline)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { session.previewVersion = nil }
        } label: {
            Label("Back to Current", systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(.bordered)

        Button {
            session.store.restoreAsCopy(version, of: session.meta)
            withAnimation(.easeInOut(duration: 0.2)) { session.previewVersion = nil }
        } label: {
            Label("Restore as Separate Note", systemImage: "plus.square.on.square")
        }
        .buttonStyle(.bordered)

        Button {
            confirmRestore = true
        } label: {
            Label("Restore", systemImage: "clock.arrow.circlepath")
        }
        .buttonStyle(.borderedProminent)
    }

    private func page(_ index: Int, width: CGFloat) -> some View {
        let height = width * (model.ratios[index] ?? 1.294)
        return ZStack {
            Color.white
            if let image = model.images[index] {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView()
            }
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .overlay(alignment: .bottomTrailing) {
            Text("\(index + 1)")
                .font(.caption.weight(.bold))
                .foregroundColor(.secondary)
                .padding(6)
        }
        .onAppear { model.load(index, width: width) }
        .onDisappear { model.unload(index) }
    }
}
