import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum LibraryFilter: Hashable {
    case all
    case favorites
    case unfiled
    case folder(UUID)
}

enum NoteSort: String, CaseIterable, Identifiable {
    case modified, created, title

    var id: String { rawValue }

    var title: String {
        switch self {
        case .modified: return "Date Modified"
        case .created: return "Date Created"
        case .title: return "Title"
        }
    }
}

struct OpenNote: Identifiable {
    let id: UUID
}

private enum TextPrompt {
    case newFolder(UUID?)
    case renameFolder(UUID)
    case renameNote(UUID)
    case newDivider
    case renameDivider(UUID)
}

struct LibraryView: View {
    @EnvironmentObject private var store: NoteStore

    @State private var filter: LibraryFilter? = .all
    @State private var search = ""
    @State private var sort: NoteSort = .modified
    @AppStorage("Inkwell.libraryLayout") private var layout = "grid"
    @State private var openNote: OpenNote?
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic

    @State private var showImporter = false
    @State private var showPhotoPicker = false
    @State private var showSettings = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var shareItem: ShareItem?
    @State private var busyMessage: String?

    @State private var prompt: TextPrompt?
    @State private var promptText = ""
    @State private var deleteTarget: NoteMeta?

    // MARK: Derived

    private var currentFolderID: UUID? {
        if case .folder(let id) = filter ?? .all { return id }
        return nil
    }

    private var screenTitle: String {
        switch filter ?? .all {
        case .all: return "All Notes"
        case .favorites: return "Favorites"
        case .unfiled: return "Unfiled"
        case .folder(let id): return store.folders.first(where: { $0.id == id })?.name ?? "Subject"
        }
    }

    private var visibleNotes: [NoteMeta] {
        var list = store.notes
        switch filter ?? .all {
        case .all: break
        case .favorites: list = list.filter { $0.isFavorite }
        case .unfiled: list = list.filter { $0.folderID == nil }
        case .folder(let id): list = list.filter { $0.folderID == id }
        }
        if !search.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(search) }
        }
        switch sort {
        case .modified: list.sort { $0.modifiedAt > $1.modifiedAt }
        case .created: list.sort { $0.createdAt > $1.createdAt }
        case .title: list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return list
    }

    private func count(in folderID: UUID) -> Int {
        store.notes.filter { $0.folderID == folderID }.count
    }

    // MARK: Body

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            NavigationStack {
                notesContent
            }
        }
        .navigationSplitViewStyle(.balanced)
        .fullScreenCover(item: $openNote) { item in
            if let meta = store.notes.first(where: { $0.id == item.id }) {
                EditorHost(meta: meta, store: store) { openNote = nil }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.urls)
        }
        .sheet(isPresented: $showSettings) {
            LibrarySettingsSheet()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.pdf, .image, .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                open(store.importFiles(urls, folderID: currentFolderID))
            case .failure(let error):
                store.errorMessage = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoSelection, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoSelection) { items in
            guard !items.isEmpty else { return }
            Task { @MainActor in
                busyMessage = "Importing photos…"
                var images: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        images.append(image)
                    }
                }
                photoSelection = []
                if let note = store.importImages(images, title: "Photos", folderID: currentFolderID) {
                    openNote = OpenNote(id: note.id)
                }
                busyMessage = nil
            }
        }
        .onChange(of: store.pendingOpenNoteID) { id in
            guard let id = id else { return }
            store.pendingOpenNoteID = nil
            openNote = OpenNote(id: id)
        }
        .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField("Name", text: $promptText)
            Button("Cancel", role: .cancel) {}
            Button("Save") { commitPrompt() }
        }
        .alert(
            "Inkwell",
            isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }),
            presenting: store.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .confirmationDialog(
            "Delete “\(deleteTarget?.title ?? "")”?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive) {
                if let target = deleteTarget { store.delete(target.id) }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("This can't be undone.")
        }
        .overlay {
            if let message = busyMessage {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(message).font(.callout)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    // MARK: Sidebar – Library, Subjects and Dividers (like Notability)

    private var sidebar: some View {
        List(selection: $filter) {
            Section {
                sidebarRow("All Notes", symbol: "doc.on.doc", count: store.notes.count)
                    .tag(LibraryFilter.all)
                sidebarRow("Favorites", symbol: "star", count: store.notes.filter { $0.isFavorite }.count)
                    .tag(LibraryFilter.favorites)
                    .dropDestination(for: String.self) { items, _ in
                        store.setFavorite(noteIDs(items))
                        return true
                    }
                sidebarRow("Unfiled", symbol: "tray", count: store.notes.filter { $0.folderID == nil }.count)
                    .tag(LibraryFilter.unfiled)
                    .dropDestination(for: String.self) { items, _ in
                        store.moveNotes(noteIDs(items), to: nil)
                        return true
                    }
            }

            let looseSubjects = store.folders(in: nil)
            if !looseSubjects.isEmpty {
                Section("Subjects") {
                    ForEach(looseSubjects) { folder in
                        subjectRow(folder)
                    }
                }
            }

            ForEach(store.dividers) { divider in
                Section {
                    if !divider.isCollapsed {
                        let subjects = store.folders(in: divider.id)
                        ForEach(subjects) { folder in
                            subjectRow(folder)
                        }
                        if subjects.isEmpty {
                            Button {
                                promptText = ""
                                prompt = .newFolder(divider.id)
                            } label: {
                                Label("Add a Subject", systemImage: "plus")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    dividerHeader(divider)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Inkwell")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    promptText = ""
                    prompt = .newFolder(nil)
                } label: {
                    Label("Subject", systemImage: "folder.badge.plus")
                        .labelStyle(.titleAndIcon)
                }
                Spacer()
                Button {
                    promptText = ""
                    prompt = .newDivider
                } label: {
                    Label("Divider", systemImage: "rectangle.stack.badge.plus")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    private func sidebarRow(_ title: String, symbol: String, count: Int) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Text("\(count)")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    private func dividerHeader(_ divider: SubjectDivider) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { store.toggleDivider(divider.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(divider.isCollapsed ? 0 : 90))
                    Text(divider.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)

            Spacer()

            Menu {
                Button {
                    promptText = ""
                    prompt = .newFolder(divider.id)
                } label: {
                    Label("New Subject in Divider", systemImage: "folder.badge.plus")
                }
                Button {
                    promptText = divider.name
                    prompt = .renameDivider(divider.id)
                } label: {
                    Label("Rename Divider", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    store.deleteDivider(divider.id)
                } label: {
                    Label("Delete Divider (keeps subjects)", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundColor(.secondary)
            }
        }
    }

    private func subjectRow(_ folder: Folder) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.folderColor(folder.colorIndex))
                .frame(width: 16, height: 16)
            Text(folder.name)
                .lineLimit(1)
            Spacer()
            Text("\(count(in: folder.id))")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .tag(LibraryFilter.folder(folder.id))
        .dropDestination(for: String.self) { items, _ in
            store.moveNotes(noteIDs(items), to: folder.id)
            return true
        }
        .contextMenu {
            Button {
                promptText = folder.name
                prompt = .renameFolder(folder.id)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Menu {
                ForEach(0..<Theme.folderColorNames.count, id: \.self) { index in
                    Button {
                        store.setFolderColor(folder.id, colorIndex: index)
                    } label: {
                        if index == folder.colorIndex % Theme.folderColorNames.count {
                            Label(Theme.folderColorNames[index], systemImage: "checkmark")
                        } else {
                            Text(Theme.folderColorNames[index])
                        }
                    }
                }
            } label: {
                Label("Colour", systemImage: "paintpalette")
            }
            Menu {
                Button("No Divider") { store.moveFolder(folder.id, toDivider: nil) }
                ForEach(store.dividers) { divider in
                    Button(divider.name) { store.moveFolder(folder.id, toDivider: divider.id) }
                }
            } label: {
                Label("Move to Divider", systemImage: "rectangle.stack")
            }
            Divider()
            Button(role: .destructive) {
                if case .folder(let selected) = filter ?? .all, selected == folder.id {
                    filter = .all
                }
                store.deleteFolder(folder.id)
            } label: {
                Label("Delete Subject (keeps notes)", systemImage: "trash")
            }
        }
    }

    private func noteIDs(_ items: [String]) -> [UUID] {
        items.compactMap { UUID(uuidString: $0) }
    }

    // MARK: Notes

    private var notesContent: some View {
        Group {
            if visibleNotes.isEmpty {
                ScrollView { emptyState }
            } else if layout == "list" {
                List {
                    ForEach(visibleNotes) { note in
                        Button {
                            openNote = OpenNote(id: note.id)
                        } label: {
                            NoteRowView(note: note)
                        }
                        .buttonStyle(.plain)
                        .draggable(note.id.uuidString)
                        .contextMenu { noteMenu(note) }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 26)], spacing: 30) {
                        ForEach(visibleNotes) { note in
                            Button {
                                openNote = OpenNote(id: note.id)
                            } label: {
                                NoteCardView(note: note)
                            }
                            .buttonStyle(.plain)
                            .draggable(note.id.uuidString)
                            .contextMenu { noteMenu(note) }
                        }
                    }
                    .padding(26)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        // Drag PDFs or images in from Files, Safari or Photos (Split View / Slide Over).
        .onDrop(of: [UTType.pdf, UTType.image], isTargeted: nil) { providers in
            busyMessage = "Importing…"
            store.importDropped(providers, folderID: currentFolderID) { created in
                busyMessage = nil
                open(created)
            }
            return true
        }
        .navigationTitle(screenTitle)
        .searchable(text: $search, prompt: "Search notes")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(NoteSort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Picker("View", selection: $layout) {
                        Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                        Label("List", systemImage: "list.bullet").tag("list")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }

                Menu {
                    Button { showImporter = true } label: {
                        Label("Import from Files…", systemImage: "folder")
                    }
                    Button { showPhotoPicker = true } label: {
                        Label("Import Photos…", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        if let note = store.importFromPasteboard(folderID: currentFolderID) {
                            openNote = OpenNote(id: note.id)
                        }
                    } label: {
                        Label("Paste PDF or Image", systemImage: "doc.on.clipboard")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }

                Button {
                    createNote()
                } label: {
                    Label("New", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
        }
    }

    @ViewBuilder
    private func noteMenu(_ note: NoteMeta) -> some View {
        Button { openNote = OpenNote(id: note.id) } label: {
            Label("Open", systemImage: "arrow.up.forward.app")
        }
        Button { store.toggleFavorite(note.id) } label: {
            Label(note.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: note.isFavorite ? "star.slash" : "star")
        }
        Button {
            promptText = note.title
            prompt = .renameNote(note.id)
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button { store.duplicate(note.id) } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        Menu {
            Button("Unfiled") { store.move(note.id, to: nil) }
            ForEach(store.folders) { folder in
                Button(folder.name) { store.move(note.id, to: folder.id) }
            }
        } label: {
            Label("Move to Subject", systemImage: "folder")
        }
        Menu {
            Button { share(note, .pdf) } label: { Label("PDF", systemImage: "doc.richtext") }
            Button { share(note, .images) } label: { Label("Page Images", systemImage: "photo.on.rectangle") }
            Button { share(note, .inkwell) } label: { Label("Inkwell Note", systemImage: "square.and.arrow.up.on.square") }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }

        Divider()

        Button(role: .destructive) { deleteTarget = note } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "pencil.and.scribble")
                .font(.system(size: 54))
                .foregroundColor(.secondary)
            Text(search.isEmpty ? "No notes here yet" : "No matching notes")
                .font(.title3.weight(.semibold))
            if search.isEmpty {
                Text("Tap + New to start writing, or import a PDF, photos or an .inkwell note. You can also drag files in from other apps.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button { createNote() } label: {
                        Label("New Note", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    Button { showImporter = true } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
        .padding(.horizontal, 32)
    }

    // MARK: Actions

    private func open(_ created: [NoteMeta]) {
        if created.count == 1, let first = created.first {
            openNote = OpenNote(id: first.id)
        }
    }

    private func createNote() {
        if let note = store.createNote(folderID: currentFolderID, style: .lined) {
            openNote = OpenNote(id: note.id)
        }
    }

    private func share(_ note: NoteMeta, _ kind: ShareKind) {
        busyMessage = "Preparing export…"
        store.export(note, kind: kind) { urls in
            busyMessage = nil
            if let urls = urls, !urls.isEmpty {
                shareItem = ShareItem(urls: urls)
            } else {
                store.errorMessage = "Couldn't prepare the export."
            }
        }
    }

    private var promptTitle: String {
        switch prompt {
        case .newFolder: return "New Subject"
        case .renameFolder: return "Rename Subject"
        case .renameNote: return "Rename Note"
        case .newDivider: return "New Divider"
        case .renameDivider: return "Rename Divider"
        case nil: return ""
        }
    }

    private func commitPrompt() {
        switch prompt {
        case .newFolder(let dividerID):
            if let folder = store.addFolder(named: promptText, dividerID: dividerID) {
                filter = .folder(folder.id)
            }
        case .renameFolder(let id):
            store.renameFolder(id, to: promptText)
        case .renameNote(let id):
            store.rename(id, to: promptText)
        case .newDivider:
            store.addDivider(named: promptText)
        case .renameDivider(let id):
            store.renameDivider(id, to: promptText)
        case nil:
            break
        }
        prompt = nil
    }
}
