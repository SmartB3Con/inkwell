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
    case modified, created, titleDate, title

    var id: String { rawValue }

    var title: String {
        switch self {
        case .modified: return "Date Modified"
        case .created: return "Date Created"
        case .titleDate: return "Date in Title"
        case .title: return "Title"
        }
    }
}

struct OpenNote: Identifiable {
    let id: UUID
    /// A library search to carry into the note (it opens with the matches highlighted).
    var query: String? = nil
}

/// Dragged subjects and dividers carry these prefixes; dragged notes are just their UUID.
private let subjectDragPrefix = "subject:"
private let dividerDragPrefix = "divider:"

private enum TextPrompt {
    case newFolder(UUID?)
    case renameFolder(UUID)
    case renameNote(UUID)
    case newDivider(UUID?)
    case renameDivider(UUID)
}

struct LibraryView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var filter: LibraryFilter = .all
    @State private var search = ""
    @State private var searchHere = false
    @State private var namesOnly = false
    @State private var contentHits: [UUID: SearchHit] = [:]
    @State private var contentQuery = ""
    @State private var readingContents = false
    @FocusState private var searchFocused: Bool

    private struct SearchRequest: Equatable {
        let text: String
        let namesOnly: Bool
        let revision: Int
    }
    @AppStorage("Inkwell.librarySort") private var sort: NoteSort = .modified
    @AppStorage("Inkwell.libraryLayout") private var layout = "grid"
    @State private var openNote: OpenNote?
    @State private var showSidebar = true
    @State private var dropTarget: String?

    @State private var showImporter = false
    @State private var takePhoto = false
    @State private var showPhotoPicker = false
    @State private var showSettings = false
    @State private var showPC = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var shareItem: ShareItem?
    @State private var busyMessage: String?

    @State private var prompt: TextPrompt?
    @State private var promptText = ""
    @State private var deleteTarget: NoteMeta?
    @State private var showCalendar = false
    @State private var showNotability = false
    @State private var infoNote: NoteMeta?
    @State private var topicalSubject: Folder?
    @State private var openAfterTopical: UUID?
    @State private var orderingDivider: SubjectDivider?
    /// "Open Note" in the import sheet: opens once the sheet has gone.
    @State private var openAfterReview: UUID?

    // MARK: Derived

    private var currentFolderID: UUID? {
        if case .folder(let id) = filter { return id }
        return nil
    }

    private var currentFolder: Folder? {
        guard let id = currentFolderID else { return nil }
        return store.folders.first { $0.id == id }
    }

    private var screenTitle: String {
        switch filter {
        case .all: return "All Notes"
        case .favorites: return "Favorites"
        case .unfiled: return "Unfiled"
        case .folder: return currentFolder?.name ?? "Subject"
        }
    }

    private var titleColor: Color {
        switch filter {
        case .favorites: return .orange
        case .unfiled: return Color(white: 0.55)
        case .folder: return currentFolder.map { Theme.folderColor($0.colorIndex) } ?? Theme.accent
        case .all: return Theme.accent
        }
    }

    private var visibleNotes: [NoteMeta] {
        var list = store.notes
        let query = SearchQuery(search)
        switch !query.isEmpty && !searchHere ? LibraryFilter.all : filter {
        case .all: break
        case .favorites: list = list.filter { $0.isFavorite }
        case .unfiled: list = list.filter { $0.folderID == nil }
        case .folder(let id): list = list.filter { $0.folderID == id }
        }
        var nameIDs = Set<UUID>()
        if !query.isEmpty {
            list = list.filter { note in
                if query.nameHit(in: note) != nil {
                    nameIDs.insert(note.id)
                    return true
                }
                return !namesOnly && contentQuery == search && contentHits[note.id] != nil
            }
        }
        switch sort {
        case .modified: list.sort { $0.modifiedAt != $1.modifiedAt ? $0.modifiedAt > $1.modifiedAt : $0.createdAt > $1.createdAt }
        case .created: list.sort { $0.createdAt > $1.createdAt }
        case .titleDate:
            // Newest first by the day in the title ("Note 2 October 2026", "CW 3 Oct", "3/10/26");
            // notes without one go by the day they were made. The same day: the newer one first.
            let calendar = Calendar.current
            let keyed = list.map { note -> (note: NoteMeta, day: Date) in
                let written = ImportDates.dateInTitle(note.title, made: note.createdAt) ?? note.createdAt
                return (note, calendar.startOfDay(for: written))
            }
            list = keyed.sorted { $0.day != $1.day ? $0.day > $1.day : $0.note.createdAt > $1.note.createdAt }.map { $0.note }
        case .title:
            // "Note 2" before "Note 10".
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        // Favourites are pinned inside a subject. All Notes follows the selected sort exactly.
        if query.isEmpty, filter != .all {
            list = list.filter { $0.isFavorite } + list.filter { !$0.isFavorite }
        }
        if !query.isEmpty {
            return list.filter { nameIDs.contains($0.id) } + list.filter { !nameIDs.contains($0.id) }
        }
        return list
    }

    private func subtitle(for notes: [NoteMeta]) -> String {
        if !SearchQuery(search).isEmpty {
            return notes.count == 1 ? "1 note matches" : "\(notes.count) notes match"
        }
        let count = notes.count == 1 ? "1 note" : "\(notes.count) notes"
        guard let latest = notes.map({ $0.modifiedAt }).max() else { return count }
        return "\(count) · edited \(latest.formatted(.relative(presentation: .named)))"
    }

    private func searchHit(for note: NoteMeta) -> SearchHit? {
        let query = SearchQuery(search)
        guard !query.isEmpty else { return nil }
        if let name = query.nameHit(in: note) { return name }
        return !namesOnly && contentQuery == search ? contentHits[note.id] : nil
    }

    /// Opens a note; when it was found by its contents, the note opens with those matches highlighted.
    private func openFromLibrary(_ note: NoteMeta) {
        var query: String?
        searchFocused = false
        if let hit = searchHit(for: note), hit.source != .title && hit.source != .file { query = search }
        openNote = OpenNote(id: note.id, query: query)
    }

    private func count(in folderID: UUID) -> Int {
        store.notes.filter { $0.folderID == folderID }.count
    }

    @MainActor private func refreshContentHits() async {
        let text = search
        let query = SearchQuery(text)
        guard !query.isEmpty, !namesOnly else {
            readingContents = false
            contentQuery = ""
            contentHits = [:]
            return
        }
        readingContents = true
        do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
        let notes = store.notes.map { ($0, store.paths(for: $0.id)) }
        let hits = await store.librarySearch.results(query, notes: notes)
        guard !Task.isCancelled, text == search else { return }
        contentQuery = text
        contentHits = hits
        readingContents = false
    }

    // MARK: Body

    var body: some View {
        Group {
            if sizeClass == .compact {
                ZStack(alignment: .leading) {
                    desk
                    if showSidebar {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .onTapGesture { toggleSidebar() }
                            .transition(.opacity)
                        sidebar
                            .frame(width: 300)
                            .transition(.move(edge: .leading))
                    }
                }
            } else {
                HStack(spacing: 0) {
                    if showSidebar {
                        sidebar
                            .frame(width: 300)
                            .transition(.move(edge: .leading))
                    }
                    desk
                }
            }
        }
        .onAppear {
            if sizeClass == .compact { showSidebar = false }
            store.indexLibraryInBackground()
        }
        .onChange(of: openNote?.id) { id in
            // Back from a note: catch up on anything that changed, and back it up.
            if id == nil {
                store.indexLibraryInBackground()
                store.refreshStudyStats()
                BackupManager.shared.backUp()
            }
        }
        .task(id: SearchRequest(text: search, namesOnly: namesOnly, revision: store.searchRevision)) {
            await refreshContentHits()
        }
        .task(id: namesOnly ? "" : search) {
            guard !namesOnly, !SearchQuery(search).isEmpty else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            store.indexLibraryInBackground(urgent: true)
        }
        .modifier(LibraryTimerAlert(timer: StudyTimer.shared, active: openNote == nil))
        .sheet(isPresented: $showCalendar) {
            StudyCalendarView(store: store) { id in openNote = OpenNote(id: id) }
        }
        .sheet(isPresented: $showNotability) {
            NotabilityImportView(store: store) { showImporter = true }
        }
        .sheet(isPresented: Binding(get: { !store.importReview.isEmpty }, set: { if !$0 { store.importReview = [] } }),
               onDismiss: {
                   if let id = openAfterReview {
                       openAfterReview = nil
                       openNote = OpenNote(id: id)
                   }
               }) {
            ImportReviewView(store: store, items: store.importReview) { id in
                openAfterReview = id
                store.importReview = []
            }
        }
        .sheet(item: $infoNote) { note in
            LibraryNoteInfo(note: note, store: store)
        }
        .sheet(item: $orderingDivider) { divider in
            SubjectOrderView(store: store, divider: divider)
        }
        .sheet(item: $topicalSubject, onDismiss: {
            if let id = openAfterTopical {
                openAfterTopical = nil
                openNote = OpenNote(id: id)
            }
        }) { subject in
            TopicalQuestionsView(store: store, subject: subject) { id in
                openAfterTopical = id
                topicalSubject = nil
            }
        }
        .overlay(alignment: .top) {
            BannerView(store: store)
                .padding(.top, 10)
        }
        .fullScreenCover(item: $openNote) { item in
            if let meta = store.notes.first(where: { $0.id == item.id }) {
                EditorHost(meta: meta, store: store, initialSearch: item.query) { openNote = nil }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.urls)
        }
        .sheet(isPresented: $showSettings) {
            LibrarySettingsSheet()
        }
        .sheet(isPresented: $showPC) { PCConnectionView() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.pdf, .image, .data, .package] + NoteStore.notabilityTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                // Then the import sheet asks where they go (see NoteStore.reviewImported).
                store.importFiles(urls, folderID: currentFolderID)
            case .failure(let error):
                store.errorMessage = error.localizedDescription
            }
        }
        .capturePhoto(requested: $takePhoto) { image in
            let title = "Photo " + Date().formatted(date: .abbreviated, time: .shortened)
            if let note = store.importImages([image], title: title, folderID: currentFolderID,
                                             origin: ImportOrigin(place: "Camera")) {
                store.reviewImported([note])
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
                if let note = store.importImages(images, title: "Photos", folderID: currentFolderID,
                                                 origin: ImportOrigin(place: "Photos")) {
                    store.reviewImported([note])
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

    // MARK: Sidebar – Library, Subjects and Dividers

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarHeader

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    smartRow("All Notes", symbol: "square.stack.fill", tint: Theme.accent,
                             count: store.notes.count, target: .all)
                    smartRow("Favorites", symbol: "star.fill", tint: .orange,
                             count: store.notes.filter { $0.isFavorite }.count, target: .favorites) { items in
                        let ids = noteIDs(items)
                        guard !ids.isEmpty else { return false }
                        store.setFavorite(ids)
                        return true
                    }
                    smartRow("Unfiled", symbol: "tray.fill", tint: Color(white: 0.6),
                             count: store.notes.filter { $0.folderID == nil }.count, target: .unfiled) { items in
                        let ids = noteIDs(items)
                        guard !ids.isEmpty else { return false }
                        store.moveNotes(ids, to: nil)
                        return true
                    }
                    calendarRow

                    looseSubjects
                        .padding(.top, 18)

                    ForEach(store.dividers(in: nil)) { divider in
                        dividerBlock(divider)
                            .padding(.top, 14)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 28)
                .animation(.easeInOut(duration: 0.2), value: store.folders)
                .animation(.easeInOut(duration: 0.2), value: store.dividers)
            }

            sidebarFooter
        }
        .background(LibraryPalette.sidebar.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }

    private var sidebarHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LibraryPalette.ink)
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(.white.opacity(0.27), lineWidth: 1))
                Image(systemName: "pencil.tip")
                    .font(.system(size: 24, weight: .semibold))
                    .rotationEffect(.degrees(23))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)
            .shadow(color: Theme.action.opacity(0.32), radius: 8, y: 3)
            .accessibilityHidden(true)

            Text("Inkwell")
                .font(.system(size: 27, weight: .bold, design: .rounded))
                .foregroundColor(.white)

            Spacer()

            // New Subject / New Divider – top right, above the subjects and dividers.
            Menu {
                Button {
                    promptText = ""
                    prompt = .newFolder(nil)
                } label: {
                    Label("New Subject", systemImage: "book.closed")
                }
                Button {
                    promptText = ""
                    prompt = .newDivider(nil)
                } label: {
                    Label("New Divider", systemImage: "rectangle.split.3x1")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .heavy))
                    Text("New")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 13)
                .frame(height: 44)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
            }
            .accessibilityLabel("New Subject or Divider")
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 16)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 10) {
            Button { showPC = true } label: {
                Label("PC & Links", systemImage: "desktopcomputer")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            Divider().frame(height: 22)
            Button { showSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .buttonStyle(.plain)
        .font(Theme.TypeScale.label)
        .foregroundColor(.white.opacity(0.88))
        .padding(4)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(12)
    }

    private func smartRow(
        _ title: String,
        symbol: String,
        tint: Color,
        count: Int,
        target: LibraryFilter,
        onDrop: (([String]) -> Bool)? = nil
    ) -> some View {
        let selected = filter == target
        let key = "smart:\(title)"
        let targeted = dropTarget == key
        return Button {
            select(target)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(selected ? .white : tint)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tint.opacity(selected ? 0.36 : 0.15))
                    )
                Text(title)
                    .font(.system(size: 15, weight: selected ? .semibold : .medium))
                    .foregroundColor(.white.opacity(selected ? 1 : 0.82))
                Spacer()
                countBadge(count, highlighted: selected)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(selected ? 0.18 : (targeted ? 0.10 : 0)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(targeted ? tint : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            guard let onDrop = onDrop, onDrop(items) else { return false }
            haptic()
            return true
        } isTargeted: { isTargeted in
            if onDrop != nil { setDropTarget(key, isTargeted) }
        }
    }

    /// Opens the study calendar; shows today's study time.
    private var calendarRow: some View {
        let today = ActivityStore.dayKey(Date())
        let seconds = store.study.values.reduce(0) { $0 + ($1.days[today] ?? 0) }
        return Button {
            showCalendar = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Theme.success)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Theme.success.opacity(0.17))
                    )
                Text("Study Calendar")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.82))
                Spacer()
                if seconds >= 60 {
                    Text(ActivityStore.short(seconds) + " today")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.62))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Today", "Mon", "3 Oct" – when a subject or divider was last written in or studied.
    private func touchedCaption(_ date: Date?) -> some View {
        Group {
            if let date = date {
                Text(TouchedCaption.text(date))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Last touched \(date.formatted(date: .abbreviated, time: .omitted))")
            }
        }
    }

    /// Subjects that aren't in a divider. Drop a subject on the header to take it out of its divider.
    private var looseSubjects: some View {
        let subjects = store.folders(in: nil)
        let key = "loose"
        return VStack(alignment: .leading, spacing: 3) {
            sectionLabel("Subjects", targeted: dropTarget == key)
                .dropDestination(for: String.self) { items, _ in
                    drop(items, into: nil)
                } isTargeted: { setDropTarget(key, $0) }

            ForEach(subjects) { folder in
                subjectRow(folder)
            }

            if subjects.isEmpty {
                Button {
                    promptText = ""
                    prompt = .newFolder(nil)
                } label: {
                    hintRow(store.dividers.isEmpty ? "Create your first subject" : "Drag a subject or divider here to take it out of a divider",
                            symbol: "plus")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func sectionLabel(_ title: String, targeted: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                .tracking(1.2)
                .foregroundColor(.white.opacity(0.45))
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(targeted ? Theme.accent.opacity(0.3) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(targeted ? Theme.accent : Color.clear, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        )
    }

    /// A divider looks like a tab sticking out of a binder. Drop subjects, or other dividers, on it
    /// to put them inside; drag it by its tab into another divider.
    private func dividerBlock(_ divider: SubjectDivider) -> AnyView {
        let subjects = store.folders(in: divider.id)
        let inner = store.dividers(in: divider.id)
        let key = "divider:\(divider.id.uuidString)"
        let targeted = dropTarget == key
        return AnyView(VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { store.toggleDivider(divider.id) }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .heavy))
                            .rotationEffect(.degrees(divider.isCollapsed ? 0 : 90))
                            .frame(width: 12)
                        Text(divider.name.uppercased())
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .tracking(1)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        touchedCaption(store.lastTouched(dividerID: divider.id))
                        Text("\(store.subjectCount(inDivider: divider.id))")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.5))
                    }
                    .foregroundColor(.white.opacity(0.78))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        orderingDivider = divider
                    } label: {
                        Label("Reorder Subjects", systemImage: "arrow.up.arrow.down")
                    }
                    Button {
                        promptText = ""
                        prompt = .newFolder(divider.id)
                    } label: {
                        Label("New Subject in Divider", systemImage: "book.closed")
                    }
                    Button {
                        promptText = ""
                        prompt = .newDivider(divider.id)
                    } label: {
                        Label("New Divider Inside", systemImage: "rectangle.split.3x1")
                    }
                    Menu {
                        if divider.parentID != nil {
                            Button("Top Level") { store.moveDivider(divider.id, into: nil) }
                        }
                        ForEach(dividerChoices(excluding: divider.id)) { other in
                            Button(store.dividerPath(other.id).map(\.name).joined(separator: " \u{203A} ")) {
                                store.moveDivider(divider.id, into: other.id)
                            }
                        }
                    } label: {
                        Label("Move Into…", systemImage: "arrow.turn.down.right")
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
                        Label("Delete Divider (keeps what's in it)", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 44)
            .background(
                DividerTabShape()
                    .fill(targeted ? Theme.accent.opacity(0.35) : Color.white.opacity(0.07))
            )
            .overlay(
                DividerTabShape()
                    .stroke(targeted ? Theme.accent : Color.white.opacity(0.06),
                            style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: targeted ? [5, 3] : []))
            )
            .scaleEffect(targeted ? 1.02 : 1)
            .animation(.easeInOut(duration: 0.18), value: targeted)
            .draggable(dividerDragPrefix + divider.id.uuidString) {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.split.3x1")
                    Text(divider.name.uppercased())
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Capsule().fill(Theme.ink))
            }
            .dropDestination(for: String.self) { items, _ in
                drop(items, into: divider.id)
            } isTargeted: { setDropTarget(key, $0) }

            if !divider.isCollapsed {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(inner) { child in
                        dividerBlock(child)
                            .padding(.top, 4)
                    }
                    ForEach(subjects) { folder in
                        subjectRow(folder)
                    }
                    if subjects.isEmpty && inner.isEmpty {
                        hintRow("Drag subjects or dividers here", symbol: "arrow.down.to.line")
                            .dropDestination(for: String.self) { items, _ in
                                drop(items, into: divider.id)
                            } isTargeted: { setDropTarget(key, $0) }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 1.5)
                        .padding(.leading, 4)
                        .padding(.vertical, 4)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        })
    }

    /// Subjects and dividers dropped on a divider (nil: the top level) go inside it. A divider
    /// never goes inside itself.
    private func drop(_ items: [String], into dividerID: UUID?) -> Bool {
        let subjects = subjectIDs(items)
        let inner = dividerIDs(items).filter { dragged in
            guard let target = dividerID else { return true }
            return !store.divider(target, isInside: dragged)
        }
        guard !subjects.isEmpty || !inner.isEmpty else { return false }
        if !subjects.isEmpty { store.placeFolders(subjects, in: dividerID) }
        inner.forEach { store.moveDivider($0, into: dividerID) }
        if let id = dividerID, store.dividers.first(where: { $0.id == id })?.isCollapsed == true {
            store.toggleDivider(id)
        }
        haptic()
        return true
    }

    /// Every divider by where it is, except `excluded` and what's inside it.
    private func dividerChoices(excluding excluded: UUID? = nil) -> [SubjectDivider] {
        store.dividers
            .filter { divider in excluded.map { !store.divider(divider.id, isInside: $0) } ?? true }
            .sorted {
                store.dividerPath($0.id).map(\.name).joined(separator: "/")
                    .localizedStandardCompare(store.dividerPath($1.id).map(\.name).joined(separator: "/")) == .orderedAscending
            }
    }

    private func subjectRow(_ folder: Folder) -> some View {
        let color = Theme.folderColor(folder.colorIndex)
        let selected = filter == .folder(folder.id)
        let key = "subject:\(folder.id.uuidString)"
        let targeted = dropTarget == key
        return Button {
            select(.folder(folder.id))
        } label: {
            HStack(spacing: 12) {
                NotebookCover(color: color)
                    .frame(width: 19, height: 24)
                    .shadow(color: .black.opacity(0.16), radius: selected ? 4 : 2, y: 1)
                Text(folder.name)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundColor(.white.opacity(selected ? 1 : 0.84))
                    .lineLimit(1)
                Spacer(minLength: 4)
                touchedCaption(store.lastTouched(folderID: folder.id))
                countBadge(count(in: folder.id), highlighted: selected)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? color.opacity(0.26) : Color.white.opacity(targeted ? 0.1 : 0))
            )
            .overlay(alignment: .leading) {
                if selected {
                    Capsule()
                        .fill(color)
                        .frame(width: 3.5, height: 20)
                        .offset(x: -2)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(targeted ? color : Color.clear, lineWidth: 1.5)
            )
            .overlay(alignment: .top) {
                if targeted {
                    Capsule().fill(color).frame(height: 3).padding(.horizontal, 8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(subjectDragPrefix + folder.id.uuidString) {
            HStack(spacing: 10) {
                NotebookCover(color: color)
                    .frame(width: 19, height: 24)
                Text(folder.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Capsule().fill(Color(red: 0.13, green: 0.13, blue: 0.2)))
        }
        // Notes enter this subject; subjects are inserted immediately above it in its divider.
        .dropDestination(for: String.self) { items, _ in
            let notes = noteIDs(items)
            if !notes.isEmpty {
                store.moveNotes(notes, to: folder.id)
                haptic()
                return true
            }
            let subjects = subjectIDs(items).filter { $0 != folder.id }
            guard !subjects.isEmpty else { return false }
            store.placeFolders(subjects, in: folder.dividerID, before: folder.id)
            haptic()
            return true
        } isTargeted: { setDropTarget(key, $0) }
        .contextMenu {
            Button {
                store.moveFolder(folder.id, by: -1)
            } label: { Label("Move Up", systemImage: "arrow.up") }
            .disabled(store.folders(in: folder.dividerID).first?.id == folder.id)
            Button {
                store.moveFolder(folder.id, by: 1)
            } label: { Label("Move Down", systemImage: "arrow.down") }
            .disabled(store.folders(in: folder.dividerID).last?.id == folder.id)
            Divider()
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
                ForEach(dividerChoices()) { divider in
                    Button(store.dividerPath(divider.id).map(\.name).joined(separator: " \u{203A} ")) {
                        store.moveFolder(folder.id, toDivider: divider.id)
                    }
                }
            } label: {
                Label("Move to Divider", systemImage: "rectangle.split.3x1")
            }
            Divider()
            Button(role: .destructive) {
                if case .folder(let selected) = filter, selected == folder.id {
                    filter = .all
                }
                store.deleteFolder(folder.id)
            } label: {
                Label("Delete Subject (keeps notes)", systemImage: "trash")
            }
        }
        .accessibilityAction(named: Text("Move Up")) { store.moveFolder(folder.id, by: -1) }
        .accessibilityAction(named: Text("Move Down")) { store.moveFolder(folder.id, by: 1) }
    }

    private func countBadge(_ count: Int, highlighted: Bool) -> some View {
        Text("\(count)")
            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundColor(.white.opacity(highlighted ? 1 : 0.62))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.white.opacity(highlighted ? 0.14 : 0)))
    }

    private func hintRow(_ text: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 13))
                .multilineTextAlignment(.leading)
        }
        .foregroundColor(.white.opacity(0.58))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        )
        .contentShape(Rectangle())
    }

    private func noteIDs(_ items: [String]) -> [UUID] {
        items.compactMap { UUID(uuidString: $0) }
    }

    private func subjectIDs(_ items: [String]) -> [UUID] {
        items.compactMap { item in
            guard item.hasPrefix(subjectDragPrefix) else { return nil }
            return UUID(uuidString: String(item.dropFirst(subjectDragPrefix.count)))
        }
    }

    private func dividerIDs(_ items: [String]) -> [UUID] {
        items.compactMap { item in
            guard item.hasPrefix(dividerDragPrefix) else { return nil }
            return UUID(uuidString: String(item.dropFirst(dividerDragPrefix.count)))
        }
    }

    private func setDropTarget(_ key: String, _ targeted: Bool) {
        if targeted {
            dropTarget = key
        } else if dropTarget == key {
            dropTarget = nil
        }
    }

    private func haptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func select(_ target: LibraryFilter) {
        searchHere = !search.isEmpty && target != .all
        withAnimation(.easeInOut(duration: 0.18)) { filter = target }
        if sizeClass == .compact { toggleSidebar() }
    }

    private func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.22)) { showSidebar.toggle() }
    }

    // MARK: Desk – the notes

    private var desk: some View {
        let notes = visibleNotes
        return VStack(spacing: 0) {
            deskHeader(notes)
            notesContent(notes)
        }
        .background(LibraryPalette.paper.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) {
            newNoteButton
                .padding(26)
        }
        // Drag PDFs or images in from Files, Safari or Photos (Split View / Slide Over).
        .onDrop(of: [UTType.pdf, UTType.image], isTargeted: nil) { providers in
            busyMessage = "Importing…"
            store.importDropped(providers, folderID: currentFolderID) { _ in
                busyMessage = nil
            }
            return true
        }
    }

    private func deskHeader(_ notes: [NoteMeta]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    deskTitle(notes).frame(minWidth: 200)
                    deskActions
                }
                VStack(spacing: 10) {
                    deskTitle(notes)
                    ScrollView(.horizontal, showsIndicators: false) { deskActions }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            searchField
            if !SearchQuery(search).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if filter != .all {
                            searchOption("All Notes", active: !searchHere) { searchHere = false }
                            searchOption(screenTitle, active: searchHere) { searchHere = true }
                            Divider().frame(height: 22)
                        }
                        searchOption("Names & Contents", active: !namesOnly) { namesOnly = false }
                        searchOption("File Names", active: namesOnly) { namesOnly = true }
                    }
                }
            } else if let subject = currentFolder {
                Button {
                    topicalSubject = subject
                } label: {
                    Label("Topical Questions", systemImage: "text.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Theme.accent.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.accent)
            }
        }
        .padding(.horizontal, sizeClass == .compact ? 12 : 24)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .background(LinearGradient(colors: [Theme.accent.opacity(0.055), .clear],
                                   startPoint: .top, endPoint: .bottom))
    }

    private func deskTitle(_ notes: [NoteMeta]) -> some View {
        HStack(spacing: 12) {
            Button(action: toggleSidebar) {
                headerChip("sidebar.left")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showSidebar ? "Hide sidebar" : "Show sidebar")
            VStack(alignment: .leading, spacing: 3) {
                Text(!SearchQuery(search).isEmpty && !searchHere ? "Search Results" : screenTitle)
                    .font(.system(size: sizeClass == .compact ? 22 : 32, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Capsule()
                        .fill(titleColor)
                        .frame(width: 26, height: 4)
                    Text(subtitle(for: notes))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var deskActions: some View {
        HStack(spacing: 8) {
            LibraryTimerChip(timer: StudyTimer.shared)
            importMenu
            sortMenu
            layoutToggle
        }
        .fixedSize()
    }

    private func headerChip(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(.primary)
            .frame(width: 44, height: 44)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(LibraryPalette.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }

    private func searchOption(_ name: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(Theme.TypeScale.label)
                .padding(.horizontal, 14).frame(minHeight: 36)
                .foregroundColor(active ? .white : Theme.accent)
                .background(active ? Theme.action : Theme.accent.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.secondary)
            TextField(namesOnly ? "Search titles and original filenames" : "Find a file, note or phrase", text: $search)
                .focused($searchFocused)
                .onChange(of: search) { value in
                    if value.isEmpty { searchHere = false; namesOnly = false }
                }
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
            if !search.isEmpty && !namesOnly && (readingContents || SearchIndexer.shared.isBusy) {
                ProgressView()
                    .scaleEffect(0.75)
                    .accessibilityLabel("Searching note contents")
            }
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .frame(maxWidth: .infinity)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(searchFocused ? Theme.accent : Theme.border, lineWidth: searchFocused ? 1.5 : 1))
        .shadow(color: searchFocused ? Theme.accent.opacity(0.09) : .clear, radius: 8, y: 3)
        .animation(Theme.quickAnimation, value: searchFocused)
    }

    private var importMenu: some View {
        Menu {
            Button { showImporter = true } label: {
                Label("Import from Files…", systemImage: "folder")
            }
            Button { showNotability = true } label: {
                Label("Import from Notability…", systemImage: "square.and.arrow.down.on.square")
            }
            Button { takePhoto = true } label: { Label("Take Photo", systemImage: "camera") }
            Button { showPhotoPicker = true } label: {
                Label("Import Photos…", systemImage: "photo.on.rectangle")
            }
            Button {
                store.importFromPasteboard(folderID: currentFolderID)
            } label: {
                Label("Paste PDF or Image", systemImage: "doc.on.clipboard")
            }
        } label: {
            headerChip("square.and.arrow.down")
        }
        .accessibilityLabel("Import")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $sort) {
                ForEach(NoteSort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            headerChip("arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }

    private var layoutToggle: some View {
        HStack(spacing: 0) {
            layoutButton("grid", symbol: "square.grid.2x2")
            layoutButton("list", symbol: "list.bullet")
        }
        .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(LibraryPalette.chip))
    }

    private func layoutButton(_ value: String, symbol: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { layout = value }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(layout == value ? .white : .secondary)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(layout == value ? Theme.action : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value == "grid" ? "Grid" : "List")
    }

    private var newNoteButton: some View {
        Button(action: createNote) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .bold))
                Text("New Note")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 24)
            .frame(height: 58)
            .background(Capsule().fill(LibraryPalette.ink))
            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
            .shadow(color: Theme.action.opacity(0.28), radius: 14, y: 6)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("New note")
    }

    @ViewBuilder
    private func notesContent(_ notes: [NoteMeta]) -> some View {
        if notes.isEmpty {
            ScrollView { emptyState }
        } else if layout == "list" {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(notes) { note in
                        Button {
                            openFromLibrary(note)
                        } label: {
                            NoteRowView(note: note, hit: searchHit(for: note), query: SearchQuery(search))
                        }
                        .buttonStyle(PressableStyle())
                        .draggable(note.id.uuidString)
                        .contextMenu { noteMenu(note) }
                    }
                }
                .padding(.horizontal, sizeClass == .compact ? 12 : 24)
                .padding(.top, 6)
                .padding(.bottom, 110)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 230), spacing: 18, alignment: .top)], spacing: 20) {
                    ForEach(notes) { note in
                        Button {
                            openFromLibrary(note)
                        } label: {
                            NoteCardView(note: note, hit: searchHit(for: note), query: SearchQuery(search))
                        }
                        .buttonStyle(PressableStyle())
                        // Over the card, not inside its button: a tap marks the note complete.
                        .overlay(alignment: .topLeading) {
                            NoteProgressButton(note: note)
                                .padding(.leading, 9)
                                .padding(.top, 9)
                        }
                        .draggable(note.id.uuidString)
                        .contextMenu { noteMenu(note) }
                    }
                }
                .padding(.horizontal, sizeClass == .compact ? 12 : 24)
                .padding(.top, 10)
                .padding(.bottom, 110)
            }
        }
    }

    @ViewBuilder
    private func noteMenu(_ note: NoteMeta) -> some View {
        Button { openNote = OpenNote(id: note.id) } label: {
            Label("Open", systemImage: "arrow.up.forward.app")
        }
        Button { infoNote = note } label: {
            Label("Info", systemImage: "info.circle")
        }
        Button { store.toggleFavorite(note.id) } label: {
            Label(note.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: note.isFavorite ? "star.slash" : "star")
        }
        Button { store.setCompleted(note.id, note.completed == nil) } label: {
            Label(note.completed == nil ? "Mark as Complete" : "Mark as Not Complete",
                  systemImage: note.completed == nil ? "checkmark.circle" : "circle")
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
        VStack(spacing: 18) {
            if !search.isEmpty {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundColor(Theme.accent)
                    .frame(width: 92, height: 92)
                    .background(Theme.accent.opacity(0.10), in: Circle())
            } else {
                ZStack {
                    ForEach(0..<3, id: \.self) { index in
                        NotebookCover(color: Theme.folderColor(index * 3 + (currentFolder?.colorIndex ?? 0)))
                            .frame(width: 84, height: 110)
                            .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
                            .rotationEffect(.degrees(Double(index - 1) * 13))
                            .offset(x: CGFloat(index - 1) * 50, y: index == 1 ? -10 : 6)
                            .zIndex(index == 1 ? 1 : 0)
                    }
                }
                .frame(height: 150)
                .padding(.bottom, 6)
            }

            Text(search.isEmpty ? "No notes here yet" : readingContents ? "Searching notes…" : "Nothing matches “\(search)”")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
            if !search.isEmpty && !readingContents {
                Button(searchHere ? "Search All Notes" : "Clear Search") {
                    if searchHere { searchHere = false } else { search = "" }
                }
                .buttonStyle(.bordered)
            } else if search.isEmpty {
                Text("Create a note, take a photo or drop a file here. You can import PDFs, images and Inkwell notes.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                HStack(spacing: 12) {
                    Button { takePhoto = true } label: {
                        Label("Take Photo", systemImage: "camera")
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Theme.accent.opacity(0.1), in: Capsule())
                    }
                    .foregroundColor(Theme.accent)
                    Button { showImporter = true } label: {
                        Label("Import a File", systemImage: "square.and.arrow.down")
                            .font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(Capsule().fill(LibraryPalette.chip))
                    }
                    .foregroundColor(.primary)
                }
                .font(Theme.TypeScale.label)
                .buttonStyle(PressableStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
        .padding(.bottom, 110)
        .padding(.horizontal, 32)
    }

    // MARK: Actions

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
        case .newDivider(let parent): return parent == nil ? "New Divider" : "New Divider Inside"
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
        case .newDivider(let parent):
            store.addDivider(named: promptText, parentID: parent)
        case .renameDivider(let id):
            store.renameDivider(id, to: promptText)
        case nil:
            break
        }
        prompt = nil
    }
}

/// The outline of a binder divider tab: square on the left, a rounded tab edge on the right.
struct DividerTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(10, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 4, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radius - 8, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - 4, y: rect.minY + radius),
                          control: CGPoint(x: rect.maxX - 6, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 4))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - 4, y: rect.maxY),
                          control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + 4, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - 4),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 4))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 4, y: rect.minY),
                          control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
