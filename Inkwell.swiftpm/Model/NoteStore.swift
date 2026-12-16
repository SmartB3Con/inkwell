import Foundation
import UIKit
import PDFKit
import UniformTypeIdentifiers

/// The library: owns every note's metadata, subjects, dividers, thumbnails, import and export.
final class NoteStore: ObservableObject {
    @Published private(set) var notes: [NoteMeta] = []
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var dividers: [SubjectDivider] = []
    /// Study time per note (read from each note's activity file) – last touched, calendar, subjects.
    @Published private(set) var study: [UUID: StudySummary] = [:]
    /// How many of each note's pages you've written on (the ring on its card).
    @Published private(set) var progress: [UUID: NoteProgress] = [:]
    @Published var errorMessage: String?
    /// Set when a file arrives from another app; the library opens it.
    @Published var pendingOpenNoteID: UUID?
    /// Notes you just brought in one at a time; the library asks where they go (with Open Note).
    @Published var importReview: [ImportedNote] = []
    /// A short confirmation shown at the top of the screen ("Imported …").
    @Published var banner: String? {
        didSet {
            guard banner != nil else { return }
            bannerWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.banner = nil }
            bannerWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }
    private var bannerWork: DispatchWorkItem?

    /// The note open in the editor (it keeps its own search index current while you write).
    var openNoteID: UUID?
    /// Notes made with New Note that haven't been closed yet. If one is closed without any
    /// change it's deleted (imported notes never go in here).
    var freshNotes = Set<UUID>()
    /// Goes up whenever handwriting has been read, so library search results refresh.
    @Published private(set) var searchRevision = 0
    let librarySearch = LibraryContentSearch()
    private var searchObserver: NSObjectProtocol?
    private var searchRefresh: DispatchWorkItem?

    private let rootURL: URL
    private let notesURL: URL
    private let foldersURL: URL
    private let dividersURL: URL
    private let thumbCache = NSCache<NSString, UIImage>()
    private let statsQueue = DispatchQueue(label: "inkwell.library.stats", qos: .utility)
    private var statsGeneration = 0
    // Accessed only on statsQueue. Reopening the library needn't reread every ink file.
    private struct CachedStats {
        let meta: NoteMeta
        let activityDate: Date?
        let summary: StudySummary
        let progress: NoteProgress
    }
    private var statsCache: [UUID: CachedStats] = [:]

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        rootURL = docs.appendingPathComponent("Inkwell", isDirectory: true)
        notesURL = rootURL.appendingPathComponent("Notes", isDirectory: true)
        foldersURL = rootURL.appendingPathComponent("folders.json")
        dividersURL = rootURL.appendingPathComponent("dividers.json")

        try? FileManager.default.createDirectory(at: notesURL, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: NoteExporter.exportRoot)
        loadAll()
        tidyLibrary()
        refreshStudyStats()
        BackupManager.shared.library = self

        searchObserver = NotificationCenter.default.addObserver(forName: SearchIndexer.didUpdate, object: nil, queue: .main) { [weak self] notification in
            guard let self = self else { return }
            if let id = notification.userInfo?["note"] as? UUID { self.invalidateSearch(id) }
            self.scheduleSearchRefresh()
        }
    }

    // MARK: Loading

    func paths(for id: UUID) -> NotePaths {
        NotePaths(dir: notesURL.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    /// Re-reads the whole library (after restoring a backup).
    func reloadFromDisk() {
        loadAll()
        tidyLibrary()
        invalidateSearch(nil)
        thumbCache.removeAllObjects()
        refreshStudyStats(invalidate: true)
        indexLibraryInBackground()
    }

    private func loadAll() {
        var loaded: [NoteMeta] = []
        let dirs = (try? FileManager.default.contentsOfDirectory(at: notesURL, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            let paths = NotePaths(dir: dir)
            guard let data = try? Data(contentsOf: paths.meta),
                  let meta = try? NoteJSON.decoder.decode(NoteMeta.self, from: data) else { continue }
            loaded.append(meta)
        }
        notes = loaded

        if let data = try? Data(contentsOf: foldersURL),
           let stored = try? NoteJSON.decoder.decode([Folder].self, from: data) {
            folders = stored
        }
        if let data = try? Data(contentsOf: dividersURL),
           let stored = try? NoteJSON.decoder.decode([SubjectDivider].self, from: data) {
            dividers = stored
        }
    }

    private func persist(_ meta: NoteMeta) {
        let paths = self.paths(for: meta.id)
        paths.ensureDirectories()
        do {
            let data = try NoteJSON.encoder.encode(meta)
            try data.write(to: paths.meta, options: .atomic)
        } catch {
            errorMessage = "Couldn't save “\(meta.title)”: \(error.localizedDescription)"
        }
    }

    private func persistFolders() {
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        if let data = try? NoteJSON.encoder.encode(folders) {
            try? data.write(to: foldersURL, options: .atomic)
        }
    }

    private func persistDividers() {
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        if let data = try? NoteJSON.encoder.encode(dividers) {
            try? data.write(to: dividersURL, options: .atomic)
        }
    }

    // MARK: Notes

    /// Thread-safe metadata write used by the editor's background autosave.
    static func writeMeta(_ meta: NoteMeta, to paths: NotePaths) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(meta) else { return }
        try? FileManager.default.createDirectory(at: paths.dir, withIntermediateDirectories: true)
        try? data.write(to: paths.meta, options: .atomic)
    }

    /// Re-reads a note from disk (after a version was restored).
    func reloadNote(_ id: UUID) {
        let paths = self.paths(for: id)
        guard let data = try? Data(contentsOf: paths.meta),
              var meta = try? NoteJSON.decoder.decode(NoteMeta.self, from: data) else { return }
        meta.modifiedAt = Date()
        update(meta)
        regenerateThumbnail(for: meta)
        // The restored ink may be older than the index, so read the note again from scratch.
        SearchIndexer.shared.reset(noteID: id, paths: paths)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: paths)
    }

    /// Brings back an old version as its own note, next to the current one.
    func restoreAsCopy(_ version: NoteVersion, of original: NoteMeta) {
        let fm = FileManager.default
        let newID = UUID()
        let target = paths(for: newID)
        do {
            try fm.createDirectory(at: target.dir, withIntermediateDirectories: true)
            for item in ["note.json", "base.pdf", "ink", "images"] {
                let source = version.url.appendingPathComponent(item)
                if fm.fileExists(atPath: source.path) {
                    try fm.copyItem(at: source, to: target.dir.appendingPathComponent(item))
                }
            }
            let data = try Data(contentsOf: target.meta)
            var meta = try NoteJSON.decoder.decode(NoteMeta.self, from: data)
            meta.id = newID
            meta.title = original.title + " (" + version.date.formatted(date: .abbreviated, time: .shortened) + ")"
            meta.folderID = original.folderID
            meta.createdAt = Date()
            meta.modifiedAt = Date()
            update(meta)
            regenerateThumbnail(for: meta)
            banner = "Restored as “\(meta.title)”"
        } catch {
            try? fm.removeItem(at: target.dir)
            errorMessage = "Couldn't restore that version: \(error.localizedDescription)"
        }
    }

    /// The editor already wrote the file; just refresh the library's copy.
    func publish(_ meta: NoteMeta) {
        searchRevision += 1
        if let index = notes.firstIndex(where: { $0.id == meta.id }) {
            notes[index] = meta
        } else {
            notes.append(meta)
        }
    }

    func update(_ meta: NoteMeta) {
        persist(meta)
        publish(meta)
    }

    @discardableResult
    func createNote(
        title: String = "Untitled Note",
        folderID: UUID? = nil,
        style: PaperStyle = .lined,
        color: PaperColor = .white,
        size: PageSizePreset = .letter
    ) -> NoteMeta? {
        let id = UUID()
        let paths = self.paths(for: id)
        paths.ensureDirectories()

        do {
            try PaperRenderer.pdfData(style: style, color: color, size: size.size).write(to: paths.pdf)
        } catch {
            errorMessage = "Couldn't create the note: \(error.localizedDescription)"
            return nil
        }

        let now = Date()
        let meta = NoteMeta(
            id: id,
            title: title,
            createdAt: now,
            modifiedAt: now,
            folderID: folderID,
            isFavorite: false,
            paperStyle: style,
            paperColor: color,
            pageSize: size,
            pages: [PageInfo(id: UUID(), kind: .template)],
            objects: []
        )
        update(meta)
        regenerateThumbnail(for: meta)
        freshNotes.insert(id)
        return meta
    }

    /// A locally assembled worksheet: save all files before publishing it to the library.
    /// It isn't a fresh blank note, so closing it without writing must never delete it.
    func createTopicalDocument(data: Data, title: String, folderID: UUID,
                               questions: [TopicalQuestion] = [], catalog: ModuleTopicCatalog? = nil) throws -> NoteMeta {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw TopicalQuestions.Failure.invalidSelection
        }
        let id = UUID()
        let target = paths(for: id)
        let now = Date()
        let meta = NoteMeta(id: id, title: title, createdAt: now, modifiedAt: now,
                            folderID: folderID, isFavorite: false, paperStyle: .blank,
                            paperColor: .white, pageSize: .a4,
                            pages: (0..<document.pageCount).map { _ in PageInfo(id: UUID(), kind: .imported) },
                            objects: [], tag: NoteTag(kind: .worksheet))
        do {
            try FileManager.default.createDirectory(at: target.dir, withIntermediateDirectories: true)
            try data.write(to: target.pdf, options: .atomic)
            if let catalog = catalog, !questions.isEmpty {
                // The PDF renderer creates one page per portion.
                var page = 0
                var mapped: [TopicalQuestion] = []
                for question in questions {
                    var copy = question
                    copy.id = UUID().uuidString
                    copy.noteID = id
                    copy.paperTitle = title
                    copy.contentSignature = nil
                    copy.classificationSignature = nil
                    copy.portions = question.portions.map { _ in
                        defer { page += 1 }
                        return QuestionPortion(page: page)
                    }
                    mapped.append(copy)
                }
                let index = PaperTopicIndex(fingerprint: TopicQuestionIndex.fingerprint(target.pdf),
                                            catalog: catalog, questions: mapped, pageCount: document.pageCount)
                try JSONEncoder().encode(index).write(to: target.dir.appendingPathComponent("topics.json"), options: .atomic)
            }
            try NoteJSON.encoder.encode(meta).write(to: target.meta, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: target.dir)
            throw error
        }
        publish(meta)
        regenerateThumbnail(for: meta)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: target)
        return meta
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: paths(for: id).dir)
        BackupManager.shared.noteDeleted(id)
        study[id] = nil
        notes.removeAll { $0.id == id }
        SearchIndexer.shared.forget(noteID: id)
        invalidateSearch(id)
    }

    func duplicate(_ id: UUID) {
        guard var meta = notes.first(where: { $0.id == id }) else { return }
        let newID = UUID()
        do {
            try FileManager.default.copyItem(at: paths(for: id).dir, to: paths(for: newID).dir)
        } catch {
            errorMessage = "Couldn't duplicate the note: \(error.localizedDescription)"
            return
        }
        meta.id = newID
        meta.title += " Copy"
        meta.createdAt = Date()
        meta.modifiedAt = Date()
        update(meta)
    }

    func rename(_ id: UUID, to title: String) {
        guard var meta = notes.first(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        meta.title = trimmed
        update(meta)
    }

    /// Marks a note complete (its ring goes full and green) or not. It isn't an edit: the note's
    /// date stays.
    func setCompleted(_ id: UUID, _ done: Bool) {
        guard var meta = notes.first(where: { $0.id == id }), (meta.completed != nil) != done else { return }
        meta.completed = done ? Date() : nil
        update(meta)
    }

    func toggleFavorite(_ id: UUID) {
        guard var meta = notes.first(where: { $0.id == id }) else { return }
        meta.isFavorite.toggle()
        update(meta)
    }

    func setFavorite(_ ids: [UUID]) {
        for id in ids {
            guard var meta = notes.first(where: { $0.id == id }), !meta.isFavorite else { continue }
            meta.isFavorite = true
            update(meta)
        }
    }

    func move(_ id: UUID, to folderID: UUID?) {
        guard var meta = notes.first(where: { $0.id == id }) else { return }
        meta.folderID = folderID
        update(meta)
    }

    func moveNotes(_ ids: [UUID], to folderID: UUID?) {
        for id in ids { move(id, to: folderID) }
    }

    // MARK: Subjects

    func folders(in dividerID: UUID?) -> [Folder] {
        folders.filter { folder in
            if let dividerID = dividerID { return folder.dividerID == dividerID }
            // Subjects whose divider was deleted count as ungrouped.
            guard let own = folder.dividerID else { return true }
            return !dividers.contains { $0.id == own }
        }
    }

    @discardableResult
    func addFolder(named name: String, dividerID: UUID? = nil) -> Folder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = Folder(id: UUID(), name: trimmed, colorIndex: folders.count, dividerID: dividerID)
        folders.append(folder)
        persistFolders()
        if let dividerID = dividerID, let index = dividers.firstIndex(where: { $0.id == dividerID }), dividers[index].isCollapsed {
            dividers[index].isCollapsed = false
            persistDividers()
        }
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = trimmed
        persistFolders()
    }

    func setFolderColor(_ id: UUID, colorIndex: Int) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].colorIndex = colorIndex
        persistFolders()
    }

    func setTopicCatalog(_ catalog: ModuleTopicCatalog, for folderID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        folders[index].topicCatalog = catalog
        persistFolders()
    }

    func moveFolder(_ id: UUID, toDivider dividerID: UUID?) {
        guard let folder = folders.first(where: { $0.id == id }), folder.dividerID != dividerID else { return }
        placeFolders([id], in: dividerID)
    }

    func placeFolders(_ ids: [UUID], in dividerID: UUID?, before target: UUID? = nil) {
        guard dividerID == nil || dividers.contains(where: { $0.id == dividerID }) else { return }
        let ordered = SubjectOrdering.moving(folders, ids: ids, into: dividerID, before: target)
        guard ordered != folders else { return }
        folders = ordered
        persistFolders()
    }

    func moveFolder(_ id: UUID, by offset: Int) {
        guard let folder = folders.first(where: { $0.id == id }) else { return }
        let siblings = folders(in: folder.dividerID)
        guard let index = siblings.firstIndex(where: { $0.id == id }), siblings.indices.contains(index + offset) else { return }
        let target = offset < 0 ? siblings[index + offset].id
            : (siblings.indices.contains(index + offset + 1) ? siblings[index + offset + 1].id : nil)
        placeFolders([id], in: folder.dividerID, before: target)
    }

    func reorderFolders(in dividerID: UUID?, from offsets: IndexSet, to destination: Int) {
        let ordered = SubjectOrdering.reordering(folders, in: dividerID, from: offsets, to: destination)
        guard ordered != folders else { return }
        folders = ordered
        persistFolders()
    }

    /// Deleting a subject keeps its notes (they become Unfiled), like Notability.
    func deleteFolder(_ id: UUID) {
        for note in notes where note.folderID == id {
            move(note.id, to: nil)
        }
        folders.removeAll { $0.id == id }
        persistFolders()
    }

    // MARK: Dividers

    @discardableResult
    func addDivider(named name: String, parentID: UUID? = nil) -> SubjectDivider? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parent = parentID.flatMap { id in dividers.contains { $0.id == id } ? id : nil }
        let divider = SubjectDivider(id: UUID(), name: trimmed, isCollapsed: false, parentID: parent)
        dividers.append(divider)
        if let parent = parent, let index = dividers.firstIndex(where: { $0.id == parent }) {
            dividers[index].isCollapsed = false
        }
        persistDividers()
        return divider
    }

    /// The dividers directly inside `parentID` (nil: the top level, which also takes dividers
    /// whose divider was deleted).
    func dividers(in parentID: UUID?) -> [SubjectDivider] {
        dividers.filter { divider in
            if let parentID = parentID { return divider.parentID == parentID }
            guard let own = divider.parentID else { return true }
            return !dividers.contains { $0.id == own }
        }
    }

    /// A divider and the dividers it's in, outermost first.
    func dividerPath(_ id: UUID?) -> [SubjectDivider] {
        var path: [SubjectDivider] = []
        var seen = Set<UUID>()
        var next = id
        while let current = next, seen.insert(current).inserted,
              let divider = dividers.first(where: { $0.id == current }) {
            path.insert(divider, at: 0)
            next = divider.parentID
        }
        return path
    }

    /// "Chemistry › AS › U1 PP": where a subject is.
    func subjectPath(_ folderID: UUID?) -> String {
        guard let id = folderID, let folder = folders.first(where: { $0.id == id }) else { return "Unfiled" }
        return (dividerPath(folder.dividerID).map(\.name) + [folder.name]).joined(separator: " \u{203A} ")
    }

    /// Whether divider `id` is `ancestor` or somewhere inside it.
    func divider(_ id: UUID, isInside ancestor: UUID) -> Bool {
        dividerPath(id).contains { $0.id == ancestor }
    }

    /// Puts a divider inside another one (nil: the top level). Never inside itself.
    func moveDivider(_ id: UUID, into parentID: UUID?) {
        guard let index = dividers.firstIndex(where: { $0.id == id }) else { return }
        if let parentID = parentID, divider(parentID, isInside: id) { return }
        dividers[index].parentID = parentID
        if let parentID = parentID, let parent = dividers.firstIndex(where: { $0.id == parentID }) {
            dividers[parent].isCollapsed = false
        }
        persistDividers()
    }

    /// How many subjects are in a divider, at any depth.
    func subjectCount(inDivider id: UUID) -> Int {
        folders(in: id).count + dividers(in: id).reduce(0) { $0 + subjectCount(inDivider: $1.id) }
    }

    func renameDivider(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = dividers.firstIndex(where: { $0.id == id }) else { return }
        dividers[index].name = trimmed
        persistDividers()
    }

    func toggleDivider(_ id: UUID) {
        guard let index = dividers.firstIndex(where: { $0.id == id }) else { return }
        dividers[index].isCollapsed.toggle()
        persistDividers()
    }

    /// Deleting a divider keeps what's in it: its subjects and dividers move out one level.
    func deleteDivider(_ id: UUID) {
        let parent = dividers.first { $0.id == id }?.parentID
        for index in folders.indices where folders[index].dividerID == id {
            folders[index].dividerID = parent
        }
        for index in dividers.indices where dividers[index].parentID == id {
            dividers[index].parentID = parent
        }
        dividers.removeAll { $0.id == id }
        persistFolders()
        persistDividers()
    }

    // MARK: Tidying (on launch and after a restore)

    private func tidyLibrary() {
        breakDividerLoops()
        nestJoinedSubjectNames()
        repairImportedDates()
    }

    /// A divider can't end up inside itself (e.g. from two backups merged together).
    private func breakDividerLoops() {
        var changed = false
        for index in dividers.indices {
            var seen: Set<UUID> = [dividers[index].id]
            var next = dividers[index].parentID
            while let current = next {
                if !seen.insert(current).inserted {
                    dividers[index].parentID = nil
                    changed = true
                    break
                }
                next = dividers.first { $0.id == current }?.parentID
            }
        }
        if changed { persistDividers() }
    }

    /// Before dividers could go inside dividers, a backup's folders in between were joined into
    /// the subject's name ("AS – U1 PP" in Chemistry). They become dividers now: Chemistry › AS ›
    /// U1 PP. Only subjects holding imported notes are touched.
    private func nestJoinedSubjectNames() {
        let separator = " \u{2013} "
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }
        var changed = false
        for folder in folders where folder.name.contains(separator) {
            guard let start = folder.dividerID, dividers.contains(where: { $0.id == start }),
                  notes.contains(where: { $0.folderID == folder.id && $0.source != nil }) else { continue }
            let parts = folder.name.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard parts.count >= 2, let name = parts.last else { continue }
            var parent = start
            for part in parts.dropLast() {
                if let found = dividers(in: parent).first(where: { same($0.name, part) }) {
                    parent = found.id
                } else {
                    let divider = SubjectDivider(id: UUID(), name: part, isCollapsed: false, parentID: parent)
                    dividers.append(divider)
                    parent = divider.id
                }
            }
            if let twin = folders.first(where: { $0.id != folder.id && $0.dividerID == parent && same($0.name, name) }) {
                // Already there under its new name: one subject.
                for note in notes where note.folderID == folder.id { move(note.id, to: twin.id) }
                folders.removeAll { $0.id == folder.id }
            } else if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[index].name = name
                folders[index].dividerID = parent
            }
            changed = true
        }
        if changed {
            persistFolders()
            persistDividers()
        }
    }

    /// Imported notes whose date Notability stamped on lots of notes at once (see `stamped`),
    /// or that are dated before the day in their title, get a better date. Only notes you
    /// haven't changed in Inkwell. Importing the backup again does better still: it reads when
    /// the ink itself was written.
    private func repairImportedDates() {
        let untouched = notes.filter { Self.isUntouchedImport($0) }
        let flags = ImportDates.stamped(untouched.map { ImportDates.DatedNote(modified: $0.modifiedAt, created: $0.createdAt) })
        for (index, note) in untouched.enumerated() {
            let date = ImportDates.lastWritten(notabilityDate: flags[index] ? nil : note.modifiedAt, ink: nil,
                                        created: note.createdAt, title: note.title, fallback: note.modifiedAt)
            guard abs(date.timeIntervalSince(note.modifiedAt)) >= 1, var source = note.source else { continue }
            var meta = note
            meta.modifiedAt = date
            source.dated = date
            meta.source = source
            update(meta)
        }
    }

    /// Imported and not changed in Inkwell since.
    private static func isUntouchedImport(_ note: NoteMeta) -> Bool {
        guard let source = note.source else { return false }
        return abs(note.modifiedAt.timeIntervalSince(source.dated ?? source.modified)) < 1
    }

    // MARK: Thumbnails

    func thumbnail(for note: NoteMeta) -> UIImage? {
        let key = "\(note.id.uuidString)-\(note.modifiedAt.timeIntervalSince1970)" as NSString
        if let cached = thumbCache.object(forKey: key) { return cached }
        guard let image = UIImage(contentsOfFile: paths(for: note.id).thumb.path) else { return nil }
        thumbCache.setObject(image, forKey: key)
        return image
    }

    func saveThumbnail(_ image: UIImage, for id: UUID) {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return }
        try? data.write(to: paths(for: id).thumb, options: .atomic)
    }

    private func regenerateThumbnail(for meta: NoteMeta) {
        let paths = self.paths(for: meta.id)
        guard let document = PDFDocument(url: paths.pdf), let page = document.page(at: 0) else { return }
        let first = meta.pages.first?.id
        let strokes = first.map { InkStorage.load(pageID: $0, paths: paths) } ?? []
        let objects = meta.objects.filter { $0.pageID == first }
        let image = NoteExporter.thumbnail(page: page, strokes: strokes, objects: objects, paths: paths, width: 320)
        saveThumbnail(image, for: meta.id)
    }

    // MARK: Import – files

    /// Imports PDFs, images and `.inkwell` backups. Returns the notes that were created.
    /// Notability .note and .ntb files and Word documents are read in the background (they open
    /// when they're in).
    @discardableResult
    func importFiles(_ urls: [URL], folderID: UUID?) -> [NoteMeta] {
        var created: [NoteMeta] = []
        var images: [UIImage] = []
        var imageTitle = "Imported Images"
        var imageOrigin: ImportOrigin?
        var failures: [String] = []
        var notability: [URL] = []
        var documents: [(url: URL, title: String, origin: ImportOrigin)] = []

        for url in urls {
            if Self.isNotabilityFile(url) {
                notability.append(url)
                continue
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            switch url.pathExtension.lowercased() {
            case "pdf":
                if let note = importPDF(at: url, folderID: folderID, origin: .file(url)) {
                    created.append(note)
                } else {
                    failures.append(url.lastPathComponent)
                }
            case "inkwell":
                if let note = importInkwell(at: url, folderID: folderID, origin: .file(url)) {
                    created.append(note)
                } else {
                    failures.append(url.lastPathComponent)
                }
            case let ext where DocumentConverter.fileExtensions.contains(ext):
                // Copied while the file can be read; it's turned into pages in the background.
                if let copy = Self.copyForConverting(url) {
                    documents.append((copy, url.deletingPathExtension().lastPathComponent, .file(url)))
                } else {
                    failures.append(url.lastPathComponent)
                }
            case "png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp":
                if let image = UIImage(contentsOfFile: url.path) {
                    images.append(image)
                    imageTitle = url.deletingPathExtension().lastPathComponent
                    imageOrigin = imageOrigin ?? .file(url)
                } else {
                    failures.append(url.lastPathComponent)
                }
            default:
                failures.append(url.lastPathComponent)
            }
        }

        if !images.isEmpty {
            let title = images.count == 1 ? imageTitle : "Imported Images"
            if let note = importImages(images, title: title, folderID: folderID, origin: imageOrigin) {
                created.append(note)
            }
        }

        if !failures.isEmpty {
            errorMessage = "Couldn't import: " + failures.joined(separator: ", ")
        }
        reviewImported(created)
        if !notability.isEmpty {
            Task { @MainActor in
                await self.importNotabilityFiles(notability, folderID: folderID)
            }
        }
        if !documents.isEmpty {
            Task { @MainActor in
                await self.importDocuments(documents, folderID: folderID)
            }
        }
        return created
    }

    private static func copyForConverting(_ url: URL) -> URL? {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("convert-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var copied = false
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
                copied = (try? fm.copyItem(at: readable, to: copy)) != nil
            }
            guard copied else { throw error ?? CocoaError(.fileReadUnknown) }
            return copy
        } catch {
            try? fm.removeItem(at: folder)
            return nil
        }
    }

    /// Word documents become notes of PDF pages to write on, like in Notability.
    @MainActor
    func importDocuments(_ documents: [(url: URL, title: String, origin: ImportOrigin)], folderID: UUID?) async {
        var created: [NoteMeta] = []
        var failed: [String] = []
        for document in documents {
            defer { try? FileManager.default.removeItem(at: document.url.deletingLastPathComponent()) }
            if let data = await DocumentConverter.pdf(from: document.url), let pdf = PDFDocument(data: data),
               let note = importPDFDocument(pdf, title: document.title, folderID: folderID, sourceURL: nil, origin: document.origin) {
                created.append(note)
            } else {
                failed.append(document.url.lastPathComponent)
            }
        }
        if !failed.isEmpty {
            errorMessage = "Couldn't open: " + failed.joined(separator: ", ")
        }
        reviewImported(created)
    }

    /// A file sent from another app ("Open in Inkwell"). Only works in the standalone build.
    func handleOpenURL(_ url: URL) {
        if Self.isNotabilityFile(url) {
            let inbox = url.path.contains("/Inbox/")
            Task { @MainActor in
                await self.importNotabilityFiles([url], folderID: nil, removeAfter: inbox)
            }
            return
        }
        // The library asks where it goes, with Open Note (see `reviewImported`).
        importFiles([url], folderID: nil)
        if url.path.contains("/Inbox/") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Import – where it goes

    /// Each note brought in one at a time: a past paper goes to its unit's past papers (see
    /// PastPaperSorter), then the library asks where the notes go, with Open Note. With a note
    /// open, the newest one opens instead and a banner says where it went.
    func reviewImported(_ notes: [NoteMeta], findPastPapers: Bool = true) {
        guard !notes.isEmpty else { return }
        Task { @MainActor in
            var reviewed: [ImportedNote] = []
            for note in notes {
                var item = ImportedNote(id: note.id)
                let paths = self.paths(for: note.id)
                let photo = note.objects.first { $0.kind == .image && $0.pageID == note.pages.first?.id }
                if findPastPapers, let module = await PastPaperSorter.module(inPDFAt: paths.pdf,
                                                                            photo: photo.map { paths.image($0.id) }) {
                    if let folder = self.subject(for: module) {
                        self.move(note.id, to: folder)
                    }
                    item.reason = "\(module.code) on the first page"
                }
                reviewed.append(item)
            }
            self.refreshStudyStats()
            if self.openNoteID != nil {
                guard let last = reviewed.last, let meta = self.notes.first(where: { $0.id == last.id }) else { return }
                self.pendingOpenNoteID = last.id
                self.banner = "Imported “\(meta.title)” into \(self.subjectPath(meta.folderID))"
                return
            }
            self.importReview = reviewed
        }
    }

    /// The subject for a past paper's unit: one you have (e.g. "U1 PP" in a Chemistry divider),
    /// or a new one (Chemistry › AS U1 PP).
    func subject(for module: PastPaperSorter.Module) -> UUID? {
        let subjects = folders.map { folder in
            PastPaperSorter.Subject(id: folder.id, name: folder.name,
                                    dividers: dividerPath(folder.dividerID).map(\.name))
        }
        if let found = PastPaperSorter.bestSubject(for: module, among: subjects) { return found }
        // Your divider for the course ("Chem"), top level first; else a new one ("Chemistry").
        let ordered = dividers(in: nil) + dividers.filter { divider in !dividers(in: nil).contains { $0.id == divider.id } }
        if let divider = PastPaperSorter.courseDivider(for: module, among: ordered.map { (id: $0.id, name: $0.name) }) {
            return addFolder(named: module.subjectName, dividerID: divider)?.id
        }
        var created = 0
        return makeSubject(for: ImportDestination(subject: module.subjectName, dividers: [module.course]), created: &created)
    }

    // MARK: Import – clipboard & drag and drop (work inside Swift Playgrounds)

    /// Copy a PDF or image in any app, then paste it into Inkwell.
    @discardableResult
    func importFromPasteboard(folderID: UUID?) -> NoteMeta? {
        let pasteboard = UIPasteboard.general
        if let data = pasteboard.data(forPasteboardType: UTType.pdf.identifier),
           let document = PDFDocument(data: data) {
            let note = importPDFDocument(document, title: "Pasted PDF", folderID: folderID, sourceURL: nil,
                                         origin: ImportOrigin(place: "Pasted"))
            reviewImported(note.map { [$0] } ?? [])
            return note
        }
        if let url = pasteboard.url, url.isFileURL {
            return importFiles([url], folderID: folderID).first
        }
        if let images = pasteboard.images, !images.isEmpty {
            let note = importImages(images, title: "Pasted Image", folderID: folderID, origin: ImportOrigin(place: "Pasted"))
            reviewImported(note.map { [$0] } ?? [])
            return note
        }
        errorMessage = "Nothing to paste. In another app, use Share → Copy on a PDF or image first."
        return nil
    }

    /// PDFs / images dragged in from Files, Safari, Photos… (iPad Split View or Slide Over).
    /// Collects results from item-provider callbacks (which run on background threads).
    private final class DropResults {
        let lock = NSLock()
        var pdfURLs: [URL] = []
        var images: [UIImage] = []

        func add(pdf url: URL) {
            lock.lock()
            pdfURLs.append(url)
            lock.unlock()
        }

        func add(image: UIImage) {
            lock.lock()
            images.append(image)
            lock.unlock()
        }
    }

    func importDropped(_ providers: [NSItemProvider], folderID: UUID?, completion: @escaping ([NoteMeta]) -> Void) {
        let group = DispatchGroup()
        let results = DropResults()
        let dropDir = NoteExporter.makeExportDirectory()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                    if let url = url {
                        // The system deletes the original after this handler returns.
                        let copy = dropDir.appendingPathComponent(url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
                            results.add(pdf: copy)
                        }
                    }
                    group.leave()
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                group.enter()
                _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                    if let image = object as? UIImage {
                        results.add(image: image)
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            var created = self.importFiles(results.pdfURLs, folderID: folderID).map { note -> NoteMeta in
                var meta = note
                meta.origin = ImportOrigin(place: "Dragged in", fileName: note.origin?.fileName ?? "")
                self.update(meta)
                return meta
            }
            if !results.images.isEmpty, let note = self.importImages(results.images, title: "Dropped Images", folderID: folderID,
                                                                     origin: ImportOrigin(place: "Dragged in")) {
                created.append(note)
                self.reviewImported([note])
            }
            completion(created)
        }
    }

    // MARK: Import – builders

    @discardableResult
    func importImages(_ images: [UIImage], title: String, folderID: UUID?, origin: ImportOrigin? = nil) -> NoteMeta? {
        guard !images.isEmpty else { return nil }
        let id = UUID()
        let paths = self.paths(for: id)
        paths.ensureDirectories()

        // Keep the picture separate from the paper so it can be selected after reopening.
        let pages = images.map { _ in PageInfo(id: UUID(), kind: .imported, sourcePhotoID: UUID()) }
        var objects: [PageObject] = []
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        do {
            try renderer.writePDF(to: paths.pdf) { ctx in
                for (page, image) in zip(pages, images) {
                    let ratio = image.size.height / max(image.size.width, 1)
                    let rect = CGRect(x: 0, y: 0, width: 612, height: max(120, min(2448, 612 * ratio)))
                    ctx.beginPage(withBounds: rect, pageInfo: [:])
                    UIColor.white.setFill()
                    UIRectFill(rect)
                    let fit = ImagePlacement.fit(image.size, in: rect)
                    guard let photoID = page.sourcePhotoID else { continue }
                    objects.append(PageObject(id: photoID, pageID: page.id, kind: .image,
                                              frame: fit, text: "", fontSize: 18, colorHex: "000000"))
                }
            }
            guard objects.count == images.count else { throw CocoaError(.fileWriteUnknown) }
            for (object, image) in zip(objects, images) {
                try autoreleasepool {
                    let prepared = NoteSession.downscaled(image, maxDimension: 3200)
                    guard let data = prepared.jpegData(compressionQuality: 0.94) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try data.write(to: paths.image(object.id), options: .atomic)
                }
            }
            let now = Date()
            let note = NoteMeta(id: id, title: title, createdAt: now, modifiedAt: now, folderID: folderID,
                                isFavorite: false, paperStyle: .blank, paperColor: .white, pageSize: .letter,
                                pages: pages, objects: objects, origin: origin)
            try NoteJSON.encoder.encode(note).write(to: paths.meta, options: .atomic)
            publish(note)
            regenerateThumbnail(for: note)
            SearchIndexer.shared.indexFromDisk(meta: note, paths: paths)
            return note
        } catch {
            try? FileManager.default.removeItem(at: paths.dir)
            errorMessage = "Couldn’t import the images. " + error.localizedDescription
            return nil
        }
    }

    func importPDF(at url: URL, folderID: UUID?, origin: ImportOrigin?) -> NoteMeta? {
        guard let document = PDFDocument(url: url) else { return nil }
        return importPDFDocument(
            document,
            title: url.deletingPathExtension().lastPathComponent,
            folderID: folderID,
            sourceURL: url,
            origin: origin
        )
    }

    private func importPDFDocument(_ document: PDFDocument, title: String, folderID: UUID?, sourceURL: URL?,
                                   origin: ImportOrigin? = nil) -> NoteMeta? {
        if document.isLocked && !document.unlock(withPassword: "") {
            errorMessage = "“\(title)” is password protected."
            return nil
        }
        guard document.pageCount > 0 else { return nil }

        let id = UUID()
        let paths = self.paths(for: id)
        paths.ensureDirectories()
        if !document.write(to: paths.pdf) {
            guard let sourceURL = sourceURL, (try? FileManager.default.copyItem(at: sourceURL, to: paths.pdf)) != nil else {
                return nil
            }
        }
        return finishImport(id: id, title: title, folderID: folderID, pageCount: document.pageCount, origin: origin)
    }

    private func importInkwell(at url: URL, folderID: UUID?, origin: ImportOrigin?) -> NoteMeta? {
        let id = UUID()
        let paths = self.paths(for: id)
        do {
            var meta = try InkwellCodec.importArchive(from: url, into: paths)
            meta.id = id
            meta.folderID = folderID
            meta.modifiedAt = Date()
            meta.origin = origin ?? meta.origin
            update(meta)
            regenerateThumbnail(for: meta)
            return meta
        } catch {
            try? FileManager.default.removeItem(at: paths.dir)
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func finishImport(id: UUID, title: String, folderID: UUID?, pageCount: Int, origin: ImportOrigin? = nil) -> NoteMeta {
        let now = Date()
        let meta = NoteMeta(
            id: id,
            title: title,
            createdAt: now,
            modifiedAt: now,
            folderID: folderID,
            isFavorite: false,
            paperStyle: .lined,
            paperColor: .white,
            pageSize: .letter,
            pages: (0..<pageCount).map { _ in PageInfo(id: UUID(), kind: .imported) },
            objects: [],
            origin: origin
        )
        update(meta)
        regenerateThumbnail(for: meta)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: self.paths(for: id))
        return meta
    }

    /// Notability's .note and .ntb files in the file picker (ZIP files, or folders on a Mac).
    static let notabilityTypes: [UTType] = [
        UTType(filenameExtension: "note", conformingTo: .data),
        UTType(filenameExtension: "note", conformingTo: .package),
        UTType("com.gingerlabs.notability.note"),
        UTType(filenameExtension: "ntb", conformingTo: .data)
    ].compactMap { $0 }

    static func isNotabilityFile(_ url: URL) -> Bool {
        ["note", "ntb"].contains(url.pathExtension.lowercased())
    }

    // MARK: Import – a whole folder (Notability backups)

    struct FolderImportResult {
        var notes = 0
        /// Notes already here that a newer copy replaced.
        var updated = 0
        var subjects = 0
        var alreadyHere = 0
        /// Older backup copies of notes that were imported from their newest copy.
        var olderCopies = 0
        /// Notes imported before whose date was wrong and has been put right.
        var redated = 0
        /// What Notability notes had that Inkwell doesn't show (recordings, sticky notes…).
        var leftOut: [String] = []
        var failed: [String] = []
    }

    /// A file found in the chosen folder, with the folders it's in (below the chosen one).
    private struct FoundFile {
        let url: URL
        let parts: [String]
    }

    private struct FoundFiles {
        var pdfs: [FoundFile] = []
        /// .note files, and .ntb files with no .note next to them.
        var notes: [FoundFile] = []
    }

    /// One copy of a Notability note, read far enough to tell copies of the same note apart.
    private struct NoteCopy {
        let file: FoundFile
        let info: NotabilityInfo
        let fileDate: Date

        /// For an .ntb: the id of the .note made at the same moment (the same note).
        var sameNote: String?

        var date: Date { info.modified ?? fileDate }

        /// Notability's own id for the note, so the same note in two folders (or renamed) is
        /// one note, while two notes with the same name stay two. An .ntb has no id; it's known
        /// by when the note was made.
        var sourceID: String {
            if let same = sameNote { return same }
            if let uuid = info.uuid, !uuid.isEmpty { return "notability:" + uuid }
            if info.isBundle, let ms = createdMilliseconds { return "notability-ntb:\(ms)" }
            return "notability-file:" + (file.parts + [file.url.lastPathComponent]).joined(separator: "/")
        }

        var createdMilliseconds: Int64? {
            info.created.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
        }
    }

    /// Where a Notability note goes.
    private enum NotePlacement {
        /// Straight into this subject (nil: Unfiled).
        case folder(UUID?)
        /// From the folders the file is in (subjects and dividers, made if needed).
        case byPath(rootName: String)
        /// Into its Notability subject (made if needed).
        case bySubject
    }

    /// Imports every PDF and Notability .note (or lone .ntb) file in a folder and the folders inside it.
    /// Folder names become subjects (a folder inside a folder: the outer one becomes a divider).
    /// Notes keep their names and dates; files still in iCloud or Dropbox are downloaded first.
    /// Notability keeps old copies of a note when it moves, so only the newest copy of each
    /// note is used, and a note imported before is replaced when the backup has a newer copy
    /// (the old pages stay in Version History). Notes with the same name in different
    /// folders are different notes.
    @MainActor
    func importFolder(_ root: URL, progress: @escaping (String, Int, Int) -> Void) async -> FolderImportResult {
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }

        var result = FolderImportResult()
        let started = Date()
        let found = await Task.detached(priority: .userInitiated) {
            // A coordinated read makes Dropbox / iCloud Drive fetch what's in the folder first.
            Self.readCoordinated(root) { Self.findImportableFiles(in: $0) } ?? Self.findImportableFiles(in: root)
        }.value
        let rootName = root.lastPathComponent

        // 1. Read each .note's id and date (this downloads it, if it's in the cloud).
        var copies: [NoteCopy] = []
        for (number, file) in found.notes.enumerated() {
            progress("Checking", number + 1, found.notes.count)
            if let copy = await Self.readCopy(file) {
                copies.append(copy)
            } else {
                result.failed.append(file.url.lastPathComponent)
            }
        }

        // 2. Group the copies of each note, newest first. An .ntb whose .note is elsewhere in
        // the backup (made at the same millisecond) joins it; the .note is read first (it holds
        // more), the .ntb only when the .note is empty.
        var madeAt: [Int64: String] = [:]
        for copy in copies where !copy.info.isBundle {
            if let ms = copy.createdMilliseconds { madeAt[ms] = copy.sourceID }
        }
        var groups: [String: [NoteCopy]] = [:]
        for var copy in copies {
            if copy.info.isBundle, let ms = copy.createdMilliseconds, let same = madeAt[ms] { copy.sameNote = same }
            groups[copy.sourceID, default: []].append(copy)
        }
        let ordered = groups.values
            .map { list in
                list.sorted { a, b in
                    if a.info.isBundle != b.info.isBundle { return !a.info.isBundle }
                    if a.date != b.date { return a.date > b.date }
                    if a.fileDate != b.fileDate { return a.fileDate > b.fileDate }
                    return a.file.url.path < b.file.url.path
                }
            }
            .sorted { $0[0].file.url.path.localizedStandardCompare($1[0].file.url.path) == .orderedAscending }

        // 3. When each note was last written in. Notability's own date, unless it stamped one date
        // on lots of notes at once; then the time of the newest ink in the note's .ntb.
        let primaries = ordered.map { $0[0] }
        let stampedNotes = ImportDates.stamped(primaries.map { ImportDates.DatedNote(modified: $0.date, created: $0.info.created) })
        let inks: [(index: Int, date: Date)] = ordered.indices.compactMap { index in
            ordered[index].first(where: { $0.info.isBundle })?.info.modified.map { (index: index, date: $0) }
        }
        let stampedInkFlags = ImportDates.stamped(inks.map { ImportDates.DatedNote(modified: $0.date, created: primaries[$0.index].info.created) })
        var inkDates: [Int: Date] = [:]
        for (number, ink) in inks.enumerated() where !stampedInkFlags[number] {
            inkDates[ink.index] = ink.date
        }

        let total = ordered.count + found.pdfs.count
        var done = 0
        for (index, list) in ordered.enumerated() {
            done += 1
            progress("Importing", done, total)
            result.olderCopies += max(0, list.filter { !$0.info.isBundle }.count - 1)
            let primary = list[0]
            let dated = ImportDates.lastWritten(notabilityDate: stampedNotes[index] ? nil : primary.date, ink: inkDates[index],
                                         created: primary.info.created, title: primary.info.title, fallback: primary.date)
            _ = await importNotability(list, placement: .byPath(rootName: rootName), dated: dated, result: &result)
            await Task.yield()
        }

        // 4. PDFs (Notability's PDF backups and exports).
        for file in found.pdfs {
            done += 1
            progress("Importing", done, total)
            await importBackupPDF(file, rootName: rootName, importStarted: started, result: &result)
            await Task.yield()
        }
        refreshStudyStats()
        return result
    }

    /// Notability .note / .ntb files picked one by one (or sent from another app). Each goes into
    /// `folderID`, or into its Notability subject when imported at the top of the library.
    @MainActor
    func importNotabilityFiles(_ urls: [URL], folderID: UUID?, removeAfter: Bool = false) async {
        var result = FolderImportResult()
        var last: NoteMeta?
        var brought: [NoteMeta] = []
        var lastWasUpToDate = false
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let copy = await Self.readCopy(FoundFile(url: url, parts: []))
            if let copy = copy {
                let before = result.alreadyHere
                let placement: NotePlacement = folderID.map { .folder($0) } ?? .bySubject
                let imported = await importNotability([copy], placement: placement, dated: nil, result: &result)
                last = imported ?? last
                lastWasUpToDate = result.alreadyHere > before
                if let imported = imported, !lastWasUpToDate { brought.append(imported) }
            } else {
                result.failed.append(url.lastPathComponent)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
            if removeAfter { try? FileManager.default.removeItem(at: url) }
        }
        refreshStudyStats()

        if !result.failed.isEmpty {
            errorMessage = "Couldn't read: " + result.failed.joined(separator: ", ")
        }
        guard let note = last else { return }
        if lastWasUpToDate && urls.count == 1 {
            banner = "“\(note.title)” is already up to date"
        }
        // The library asks where they go, with Open Note.
        reviewImported(brought, findPastPapers: false)
    }

    /// Reads a .note's (or .ntb's) id, name and dates.
    private static func readCopy(_ file: FoundFile) async -> NoteCopy? {
        await Task.detached(priority: .userInitiated) { () -> NoteCopy? in
            readCoordinated(file.url) { url in
                guard let package = NotabilityPackage(url: url) else { return nil }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return NoteCopy(file: file, info: NotabilityInfo(package: package), fileDate: date)
            }
        }.value
    }

    /// Brings over the newest copy of one Notability note (an older one only when the newest
    /// has nothing in it). Returns the note in the library afterwards.
    @MainActor
    private func importNotability(_ copies: [NoteCopy], placement: NotePlacement, dated: Date?,
                                  result: inout FolderImportResult) async -> NoteMeta? {
        guard let newest = copies.first else { return nil }
        let sourceID = newest.sourceID
        let when = dated ?? ImportDates.lastWritten(notabilityDate: newest.date, ink: nil, created: newest.info.created,
                                             title: newest.info.title, fallback: newest.date)
        let existing = notes.first { $0.source?.id == sourceID }
        if let existing = existing, let known = existing.source?.modified, newest.date.timeIntervalSince(known) < 1 {
            result.alreadyHere += 1
            return redate(existing, to: when, result: &result)
        }
        if let existing = existing, existing.id == openNoteID {
            result.failed.append("“\(existing.title)” (close it, then import again)")
            return nil
        }
        let pageIDs = existing?.pages.map(\.id) ?? []

        var chosen: (copy: NoteCopy, note: NotabilityNote, staged: StagedNote)?
        for copy in copies {
            let built = await Task.detached(priority: .userInitiated) { () -> (NotabilityNote, StagedNote)? in
                Self.readCoordinated(copy.file.url) { url in
                    guard let package = NotabilityPackage(url: url),
                          let note = try? NotabilityReader.read(package, info: copy.info,
                                                                 fallbackTitle: copy.file.url.deletingPathExtension().lastPathComponent),
                          let staged = try? NotabilityImporter.stage(note, reusing: pageIDs) else { return nil }
                    return (note, staged)
                }
            }.value
            guard let built = built else { continue }
            let (note, staged) = built
            if note.hasContent || chosen == nil {
                chosen?.staged.discard()
                chosen = (copy, note, staged)
                if note.hasContent { break }
            } else {
                staged.discard()
            }
        }
        guard let picked = chosen else {
            result.failed.append(newest.file.url.lastPathComponent)
            return nil
        }
        if let existing = existing, let known = existing.source?.modified, picked.copy.date.timeIntervalSince(known) < 1 {
            picked.staged.discard()
            result.alreadyHere += 1
            return redate(existing, to: when, result: &result)
        }
        for thing in picked.note.leftOut where !result.leftOut.contains(thing) {
            result.leftOut.append(thing)
        }

        let source = ImportSource(id: sourceID, modified: picked.copy.date, dated: when)
        let origin = ImportOrigin.file(picked.copy.file.url)
        if let existing = existing {
            guard let meta = replaceContents(of: existing, with: picked.staged, title: picked.note.title,
                                             modified: when, paperStyle: picked.note.paperStyle, source: source,
                                             origin: origin) else {
                result.failed.append(picked.copy.file.url.lastPathComponent)
                return nil
            }
            result.updated += 1
            return meta
        }

        let folderID: UUID?
        switch placement {
        case .folder(let id):
            folderID = id
        case .byPath(let rootName):
            folderID = makeSubject(for: importDestination(parts: picked.copy.file.parts, rootName: rootName), created: &result.subjects)
        case .bySubject:
            folderID = makeSubject(for: picked.copy.info.subject.map { ImportDestination(subject: $0, dividers: []) }, created: &result.subjects)
        }
        guard let meta = addStagedNote(picked.staged, title: picked.note.title,
                                       created: picked.copy.info.created ?? when, modified: when,
                                       folderID: folderID, paperStyle: picked.note.paperStyle, source: source,
                                       origin: origin) else {
            result.failed.append(picked.copy.file.url.lastPathComponent)
            return nil
        }
        result.notes += 1
        return meta
    }

    /// A note imported before that hasn't changed since: put its date right if Inkwell got it
    /// wrong then (only while you haven't changed the note in Inkwell).
    private func redate(_ note: NoteMeta, to date: Date, result: inout FolderImportResult) -> NoteMeta {
        guard Self.isUntouchedImport(note), var source = note.source,
              abs(note.modifiedAt.timeIntervalSince(date)) >= 1 else { return note }
        var meta = note
        meta.modifiedAt = date
        source.dated = date
        meta.source = source
        update(meta)
        result.redated += 1
        return meta
    }

    /// One PDF from a backup: new, already here, or a newer copy of a PDF imported before.
    @MainActor
    private func importBackupPDF(_ file: FoundFile, rootName: String, importStarted: Date, result: inout FolderImportResult) async {
        let title = file.url.deletingPathExtension().lastPathComponent
        let destination = importDestination(parts: file.parts, rootName: rootName)
        let folderID = existingSubject(for: destination)
        let fileDate = try? file.url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let modified = fileDate?.contentModificationDate ?? Date()
        // A file the cloud app downloaded just now carries the download time, not when it changed.
        let fresh = modified > importStarted.addingTimeInterval(-120)
        let sourceID = "pdf:" + title

        // Same name in the same subject; a subject that doesn't exist yet holds nothing.
        let subjectMissing = destination != nil && folderID == nil
        let existing = subjectMissing ? nil : notes.first { note in
            note.folderID == folderID && (note.source?.id == sourceID || (note.source == nil && note.title == title))
        }
        if let existing = existing {
            let known = existing.source?.modified ?? existing.modifiedAt
            guard modified.timeIntervalSince(known) >= 1 else {
                result.alreadyHere += 1
                if !fresh {
                    _ = redate(existing, to: ImportDates.lastWritten(notabilityDate: modified, ink: nil, created: nil, title: title,
                                                              fallback: modified), result: &result)
                }
                return
            }
            guard existing.id != openNoteID else {
                result.failed.append("“\(existing.title)” (close it, then import again)")
                return
            }
        }

        let pageIDs = existing?.pages.map(\.id) ?? []
        let stagedPDF = await Task.detached(priority: .userInitiated) { () -> (note: StagedNote, written: Date?)? in
            Self.readCoordinated(file.url) { url in Self.stagePDF(at: url, reusing: pageIDs) }
        }.value
        guard let staged = stagedPDF?.note else {
            result.failed.append(file.url.lastPathComponent)
            return
        }
        // Notability writes a backup PDF each time the note changes, and stamps it inside.
        let written = fresh ? (stagedPDF?.written ?? modified) : modified
        let created = fileDate?.creationDate.flatMap { fresh ? nil : $0 }
        let when = ImportDates.lastWritten(notabilityDate: written, ink: nil, created: created, title: title, fallback: written)
        let source = ImportSource(id: sourceID, modified: modified, dated: when)
        if let existing = existing {
            if replaceContents(of: existing, with: staged, title: existing.title, modified: when, paperStyle: nil, source: source,
                               origin: .file(file.url)) != nil {
                result.updated += 1
            } else {
                result.failed.append(file.url.lastPathComponent)
            }
            return
        }
        let folder = makeSubject(for: destination, created: &result.subjects)
        if addStagedNote(staged, title: title, created: min(created ?? when, when), modified: when,
                         folderID: folder, paperStyle: .lined, source: source, origin: .file(file.url)) != nil {
            result.notes += 1
        } else {
            result.failed.append(file.url.lastPathComponent)
        }
    }

    /// The PDF staged as a note, and the date inside it (when it was last written).
    private static func stagePDF(at url: URL, reusing pageIDs: [UUID]) -> (note: StagedNote, written: Date?)? {
        guard let document = PDFDocument(url: url) else { return nil }
        let attributes = document.documentAttributes
        let written = (attributes?[PDFDocumentAttribute.modificationDateAttribute] as? Date)
            ?? (attributes?[PDFDocumentAttribute.creationDateAttribute] as? Date)
        if document.isLocked && !document.unlock(withPassword: "") { return nil }
        guard document.pageCount > 0 else { return nil }
        let fm = FileManager.default
        let paths = NotePaths(dir: fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true))
        paths.ensureDirectories()
        if !document.write(to: paths.pdf) {
            try? fm.removeItem(at: paths.pdf)
            guard (try? fm.copyItem(at: url, to: paths.pdf)) != nil else {
                try? fm.removeItem(at: paths.dir)
                return nil
            }
        }
        let pages = (0..<document.pageCount).map { PageInfo(id: $0 < pageIDs.count ? pageIDs[$0] : UUID(), kind: .imported) }
        return (StagedNote(paths: paths, pages: pages, objects: []), written)
    }

    /// Moves a staged note into the library as a new note.
    private func addStagedNote(_ staged: StagedNote, title: String, created: Date, modified: Date,
                               folderID: UUID?, paperStyle: PaperStyle, source: ImportSource, origin: ImportOrigin?) -> NoteMeta? {
        let id = UUID()
        let target = paths(for: id)
        do {
            try FileManager.default.moveItem(at: staged.paths.dir, to: target.dir)
        } catch {
            staged.discard()
            return nil
        }
        let meta = NoteMeta(
            id: id,
            title: title,
            createdAt: created,
            modifiedAt: modified,
            folderID: folderID,
            isFavorite: false,
            paperStyle: paperStyle,
            paperColor: .white,
            pageSize: .letter,
            pages: staged.pages,
            objects: staged.objects,
            source: source,
            origin: origin
        )
        update(meta)
        regenerateThumbnail(for: meta)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: target)
        return meta
    }

    /// Puts a newer copy's pages in place of a note imported before. The note keeps its place,
    /// favourite and page times; what it looked like before stays in Version History.
    private func replaceContents(of existing: NoteMeta, with staged: StagedNote, title: String, modified: Date,
                                 paperStyle: PaperStyle?, source: ImportSource, origin: ImportOrigin?) -> NoteMeta? {
        let fm = FileManager.default
        let target = paths(for: existing.id)
        VersionStore.snapshot(paths: target)
        // Files are swapped rather than rewritten: the version just saved shares them.
        do {
            if fm.fileExists(atPath: target.pdf.path) {
                _ = try fm.replaceItemAt(target.pdf, withItemAt: staged.paths.pdf)
            } else {
                try fm.moveItem(at: staged.paths.pdf, to: target.pdf)
            }
        } catch {
            staged.discard()
            return nil
        }
        for folder in ["ink", "images"] {
            let old = target.dir.appendingPathComponent(folder, isDirectory: true)
            let new = staged.paths.dir.appendingPathComponent(folder, isDirectory: true)
            try? fm.removeItem(at: old)
            if (try? fm.moveItem(at: new, to: old)) == nil {
                try? fm.createDirectory(at: old, withIntermediateDirectories: true)
            }
        }
        try? fm.removeItem(at: target.drawingsDir)
        staged.discard()

        var meta = existing
        meta.title = title
        meta.modifiedAt = modified
        meta.pages = staged.pages
        meta.objects = staged.objects
        meta.source = source
        meta.origin = origin ?? meta.origin
        if let style = paperStyle { meta.paperStyle = style }
        update(meta)
        regenerateThumbnail(for: meta)
        invalidateSearch(meta.id)
        SearchIndexer.shared.reset(noteID: meta.id, paths: target)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: target)
        return meta
    }

    private static func findImportableFiles(in root: URL) -> FoundFiles {
        var found = FoundFiles()
        var bundles: [FoundFile] = []
        let rootParts = root.standardizedFileURL.pathComponents
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return found }
        for case let url as URL in enumerator {
            var name = url.lastPathComponent
            // Not downloaded from iCloud yet: ".Lecture 3.pdf.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
            } else if name.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            let real = url.deletingLastPathComponent().appendingPathComponent(name)
            // An Inkwell note (e.g. an Inkwell backup in the same folder) isn't a Notability note.
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("note.json").path) {
                enumerator.skipDescendants()
                continue
            }
            let parts = Array(real.deletingLastPathComponent().standardizedFileURL.pathComponents.dropFirst(rootParts.count))
            switch real.pathExtension.lowercased() {
            case "pdf":
                found.pdfs.append(FoundFile(url: real, parts: parts))
            case "note":
                found.notes.append(FoundFile(url: real, parts: parts))
                enumerator.skipDescendants()   // an unzipped .note package is one note
            case "ntb":
                bundles.append(FoundFile(url: real, parts: parts))
                enumerator.skipDescendants()
            default:
                break
            }
        }
        // Notability's own PDF of a note sits next to its .note, which has more in it; so does
        // its .ntb (Notability 16), which is only read when there's no .note.
        let noteNames = Set(found.notes.map { $0.url.deletingPathExtension().path.lowercased() })
        let bundleNames = Set(bundles.map { $0.url.deletingPathExtension().path.lowercased() })
        found.pdfs.removeAll { pdf in
            let name = pdf.url.deletingPathExtension().path.lowercased()
            return noteNames.contains(name) || bundleNames.contains(name)
        }
        found.notes += bundles.filter { !noteNames.contains($0.url.deletingPathExtension().path.lowercased()) }
        found.pdfs.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        found.notes.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return found
    }

    /// Reads a file through a file coordinator, which downloads it from iCloud or Dropbox first.
    private static func readCoordinated<T>(_ url: URL, _ body: (URL) -> T?) -> T? {
        var value: T?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
            value = body(readable)
        }
        return value
    }

    /// The subject a file belongs in, from the folders it's in: the last folder is the subject,
    /// the folders around it dividers (inside each other). nil: Unfiled.
    private struct ImportDestination {
        let subject: String
        /// Outermost first.
        let dividers: [String]
    }

    private func importDestination(parts rawParts: [String], rootName: String) -> ImportDestination? {
        func isBackupFolder(_ name: String) -> Bool { name.compare("Notability", options: .caseInsensitive) == .orderedSame }
        var parts = rawParts
        // The "Notability" backup folder itself is neither a divider nor a subject.
        while let first = parts.first, isBackupFolder(first) { parts.removeFirst() }
        let subject: String
        var outer: [String] = []
        if let last = parts.last {
            // Each folder is named for itself: Chemistry › AS › U1 PP, not "AS – U1 PP".
            subject = last
            outer = Array(parts.dropLast())
        } else {
            // Files straight inside the chosen folder: that folder is the subject.
            guard rawParts.isEmpty, !isBackupFolder(rootName) else { return nil }
            subject = rootName
        }
        if subject.compare("Unfiled", options: .caseInsensitive) == .orderedSame { return nil }
        return ImportDestination(subject: subject, dividers: outer)
    }

    /// The divider for each name in `names`, each inside the one before (the first one anywhere,
    /// preferring the top level). nil if one is missing, unless `create` makes it.
    private func dividerChain(_ names: [String], create: Bool) -> (id: UUID?, found: Bool) {
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }
        var parent: UUID?
        for (index, name) in names.enumerated() {
            let found = index == 0
                ? (dividers(in: nil).first { same($0.name, name) } ?? dividers.first { same($0.name, name) })
                : dividers(in: parent).first { same($0.name, name) }
            if let found = found {
                parent = found.id
            } else if create, let made = addDivider(named: name, parentID: parent) {
                parent = made.id
            } else {
                return (nil, false)
            }
        }
        return (parent, true)
    }

    /// The subject for a destination if it's already here. A subject of the same name in
    /// another divider is a different subject.
    private func existingSubject(for destination: ImportDestination?) -> UUID? {
        guard let destination = destination else { return nil }
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }
        let chain = dividerChain(destination.dividers, create: false)
        guard chain.found else { return nil }
        return folders(in: chain.id).first { same($0.name, destination.subject) }?.id
    }

    /// The subject for a destination, made (with its dividers) if it doesn't exist yet.
    private func makeSubject(for destination: ImportDestination?, created: inout Int) -> UUID? {
        guard let destination = destination else { return nil }
        if let existing = existingSubject(for: destination) { return existing }
        let chain = dividerChain(destination.dividers, create: true)
        guard let folder = addFolder(named: destination.subject, dividerID: chain.id) else { return nil }
        created += 1
        return folder.id
    }

    // MARK: Study time

    func refreshStudyStats(invalidate: Bool = false) {
        statsGeneration += 1
        let generation = statsGeneration
        let items = notes.map { ($0, paths(for: $0.id)) }
        statsQueue.async { [weak self] in
            guard let self = self else { return }
            if invalidate { self.statsCache.removeAll() }
            let kept = Set(items.map { $0.0.id })
            self.statsCache = self.statsCache.filter { kept.contains($0.key) }
            var result: [UUID: StudySummary] = [:]
            var written: [UUID: NoteProgress] = [:]
            for (meta, paths) in items {
                let date = (try? ActivityStore.url(for: paths).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let cached = self.statsCache[meta.id], cached.meta == meta, cached.activityDate == date {
                    result[meta.id] = cached.summary
                    written[meta.id] = cached.progress
                } else {
                    let summary = ActivityStore.summary(paths: paths)
                    let progress = Self.progress(of: meta, paths: paths)
                    result[meta.id] = summary
                    written[meta.id] = progress
                    self.statsCache[meta.id] = CachedStats(meta: meta, activityDate: date, summary: summary, progress: progress)
                }
            }
            DispatchQueue.main.async {
                guard self.statsGeneration == generation else { return }
                if self.study != result { self.study = result }
                if self.progress != written { self.progress = written }
            }
        }
    }

    /// Pages with writing on them: ink (more than a dot or two), a text box or a picture.
    static func progress(of meta: NoteMeta, paths: NotePaths) -> NoteProgress {
        let fm = FileManager.default
        let withObjects = Set(meta.objects.map { $0.pageID })
        var written = 0
        for page in meta.pages {
            if withObjects.contains(page.id) {
                written += 1
                continue
            }
            let size = ((try? fm.attributesOfItem(atPath: paths.ink(page.id).path))?[.size] as? NSNumber)?.intValue ?? 0
            if size > 200 || fm.fileExists(atPath: paths.drawing(page.id).path) { written += 1 }
        }
        return NoteProgress(pages: meta.pages.count, written: written)
    }

    /// New to you: brought in (or made) in the last week and not written in or studied yet.
    func isNew(_ note: NoteMeta) -> Bool {
        let arrived = note.origin?.date ?? note.createdAt
        return Date().timeIntervalSince(arrived) < 7 * 86_400 && (progress[note.id]?.written ?? 0) == 0
            && (study[note.id]?.total ?? 0) < 60
    }

    /// When you last wrote in or studied a note.
    func lastTouched(_ note: NoteMeta) -> Date {
        let studied = study[note.id].map { Date(timeIntervalSinceReferenceDate: $0.last) } ?? .distantPast
        return max(note.modifiedAt, studied)
    }

    func lastTouched(folderID: UUID) -> Date? {
        notes.filter { $0.folderID == folderID }.map { lastTouched($0) }.max()
    }

    func lastTouched(dividerID: UUID) -> Date? {
        let subjects = folders(in: dividerID).compactMap { lastTouched(folderID: $0.id) }
        let inner = dividers(in: dividerID).compactMap { lastTouched(dividerID: $0.id) }
        return (subjects + inner).max()
    }

    // MARK: Search

    /// Reads the handwriting in every note that isn't indexed yet, quietly in the background.
    /// Notes that are already up to date are skipped in a few milliseconds.
    func indexLibraryInBackground(urgent: Bool = false) {
        for meta in notes.sorted(by: { $0.modifiedAt > $1.modifiedAt }) where meta.id != openNoteID {
            SearchIndexer.shared.indexFromDisk(meta: meta, paths: paths(for: meta.id), urgent: urgent)
        }
    }

    private func invalidateSearch(_ id: UUID?) {
        Task { await librarySearch.invalidate(id) }
    }

    private func scheduleSearchRefresh() {
        searchRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.searchRevision += 1 }
        searchRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: Export (from the library, note not open)

    func export(_ meta: NoteMeta, kind: ShareKind, completion: @escaping ([URL]?) -> Void) {
        let paths = self.paths(for: meta.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let urls = NoteExporter.export(kind: kind, meta: meta, paths: paths, strokes: nil)
            DispatchQueue.main.async { completion(urls) }
        }
    }
}
