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
    @Published var errorMessage: String?
    /// Set when a file arrives from another app; the library opens it.
    @Published var pendingOpenNoteID: UUID?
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
    private var corpusCache: [UUID: SearchCorpus] = [:]
    private var searchObserver: NSObjectProtocol?
    private var searchRefresh: DispatchWorkItem?

    private let rootURL: URL
    private let notesURL: URL
    private let foldersURL: URL
    private let dividersURL: URL
    private let thumbCache = NSCache<NSString, UIImage>()

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        rootURL = docs.appendingPathComponent("Inkwell", isDirectory: true)
        notesURL = rootURL.appendingPathComponent("Notes", isDirectory: true)
        foldersURL = rootURL.appendingPathComponent("folders.json")
        dividersURL = rootURL.appendingPathComponent("dividers.json")

        try? FileManager.default.createDirectory(at: notesURL, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: NoteExporter.exportRoot)
        loadAll()
        refreshStudyStats()
        BackupManager.shared.library = self

        searchObserver = NotificationCenter.default.addObserver(forName: SearchIndexer.didUpdate, object: nil, queue: .main) { [weak self] notification in
            guard let self = self else { return }
            if let id = notification.userInfo?["note"] as? UUID { self.corpusCache[id] = nil }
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
        corpusCache = [:]
        thumbCache.removeAllObjects()
        refreshStudyStats()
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
        if let index = notes.firstIndex(where: { $0.id == meta.id }) {
            notes[index] = meta
        } else {
            notes.append(meta)
        }
    }

    func update(_ meta: NoteMeta) {
        persist(meta)
        if let index = notes.firstIndex(where: { $0.id == meta.id }) {
            notes[index] = meta
        } else {
            notes.append(meta)
        }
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

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: paths(for: id).dir)
        BackupManager.shared.noteDeleted(id)
        study[id] = nil
        notes.removeAll { $0.id == id }
        SearchIndexer.shared.forget(noteID: id)
        corpusCache[id] = nil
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

    func moveFolder(_ id: UUID, toDivider dividerID: UUID?) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].dividerID = dividerID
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
    func addDivider(named name: String) -> SubjectDivider? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let divider = SubjectDivider(id: UUID(), name: trimmed, isCollapsed: false)
        dividers.append(divider)
        persistDividers()
        return divider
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

    /// Deleting a divider keeps its subjects; they just become ungrouped.
    func deleteDivider(_ id: UUID) {
        for index in folders.indices where folders[index].dividerID == id {
            folders[index].dividerID = nil
        }
        dividers.removeAll { $0.id == id }
        persistFolders()
        persistDividers()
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
    @discardableResult
    func importFiles(_ urls: [URL], folderID: UUID?) -> [NoteMeta] {
        var created: [NoteMeta] = []
        var images: [UIImage] = []
        var imageTitle = "Imported Images"
        var failures: [String] = []

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            switch url.pathExtension.lowercased() {
            case "pdf":
                if let note = importPDF(at: url, folderID: folderID) {
                    created.append(note)
                } else {
                    failures.append(url.lastPathComponent)
                }
            case "inkwell":
                if let note = importInkwell(at: url, folderID: folderID) {
                    created.append(note)
                } else {
                    failures.append(url.lastPathComponent)
                }
            case "png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp":
                if let image = UIImage(contentsOfFile: url.path) {
                    images.append(image)
                    imageTitle = url.deletingPathExtension().lastPathComponent
                } else {
                    failures.append(url.lastPathComponent)
                }
            default:
                failures.append(url.lastPathComponent)
            }
        }

        if !images.isEmpty {
            let title = images.count == 1 ? imageTitle : "Imported Images"
            if let note = importImages(images, title: title, folderID: folderID) {
                created.append(note)
            }
        }

        if !failures.isEmpty {
            errorMessage = "Couldn't import: " + failures.joined(separator: ", ")
        }
        return created
    }

    /// A file sent from another app ("Open in Inkwell"). Only works in the standalone build.
    func handleOpenURL(_ url: URL) {
        let created = importFiles([url], folderID: nil)
        if url.path.contains("/Inbox/") {
            try? FileManager.default.removeItem(at: url)
        }
        if let first = created.first {
            pendingOpenNoteID = first.id
            banner = "Imported “\(first.title)” into Inkwell"
        }
    }

    // MARK: Import – clipboard & drag and drop (work inside Swift Playgrounds)

    /// Copy a PDF or image in any app, then paste it into Inkwell.
    @discardableResult
    func importFromPasteboard(folderID: UUID?) -> NoteMeta? {
        let pasteboard = UIPasteboard.general
        if let data = pasteboard.data(forPasteboardType: UTType.pdf.identifier),
           let document = PDFDocument(data: data) {
            return importPDFDocument(document, title: "Pasted PDF", folderID: folderID, sourceURL: nil)
        }
        if let url = pasteboard.url, url.isFileURL {
            return importFiles([url], folderID: folderID).first
        }
        if let images = pasteboard.images, !images.isEmpty {
            return importImages(images, title: "Pasted Image", folderID: folderID)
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
            var created = self.importFiles(results.pdfURLs, folderID: folderID)
            if !results.images.isEmpty, let note = self.importImages(results.images, title: "Dropped Images", folderID: folderID) {
                created.append(note)
            }
            completion(created)
        }
    }

    // MARK: Import – builders

    @discardableResult
    func importImages(_ images: [UIImage], title: String, folderID: UUID?) -> NoteMeta? {
        guard !images.isEmpty else { return nil }
        let id = UUID()
        let paths = self.paths(for: id)
        paths.ensureDirectories()

        let width: CGFloat = 612
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: 792))
        let data = renderer.pdfData { ctx in
            for image in images {
                let ratio = image.size.height / max(image.size.width, 1)
                let rect = CGRect(x: 0, y: 0, width: width, height: max(120, width * ratio))
                ctx.beginPage(withBounds: rect, pageInfo: [:])
                UIColor.white.setFill()
                UIRectFill(rect)
                image.draw(in: rect)
            }
        }

        do {
            try data.write(to: paths.pdf)
        } catch {
            errorMessage = "Couldn't import the images: \(error.localizedDescription)"
            return nil
        }

        return finishImport(id: id, title: title, folderID: folderID, pageCount: images.count)
    }

    private func importPDF(at url: URL, folderID: UUID?) -> NoteMeta? {
        guard let document = PDFDocument(url: url) else { return nil }
        return importPDFDocument(
            document,
            title: url.deletingPathExtension().lastPathComponent,
            folderID: folderID,
            sourceURL: url
        )
    }

    private func importPDFDocument(_ document: PDFDocument, title: String, folderID: UUID?, sourceURL: URL?) -> NoteMeta? {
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
        return finishImport(id: id, title: title, folderID: folderID, pageCount: document.pageCount)
    }

    private func importInkwell(at url: URL, folderID: UUID?) -> NoteMeta? {
        let id = UUID()
        let paths = self.paths(for: id)
        do {
            var meta = try InkwellCodec.importArchive(from: url, into: paths)
            meta.id = id
            meta.folderID = folderID
            meta.modifiedAt = Date()
            update(meta)
            regenerateThumbnail(for: meta)
            return meta
        } catch {
            try? FileManager.default.removeItem(at: paths.dir)
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func finishImport(id: UUID, title: String, folderID: UUID?, pageCount: Int) -> NoteMeta {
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
            objects: []
        )
        update(meta)
        regenerateThumbnail(for: meta)
        SearchIndexer.shared.indexFromDisk(meta: meta, paths: self.paths(for: id))
        return meta
    }

    // MARK: Import – a whole folder (Notability backups)

    struct FolderImportResult {
        var notes = 0
        var subjects = 0
        var alreadyHere = 0
        var notabilityFiles = 0
        var failed: [String] = []
    }

    /// Imports every PDF in a folder and the folders inside it. Folder names become subjects
    /// (a folder inside a folder: the outer one becomes a divider). Notes keep their names and
    /// dates; files still in iCloud are downloaded first. A note that's already here is skipped.
    @MainActor
    func importFolder(_ root: URL, progress: @escaping (Int, Int) -> Void) async -> FolderImportResult {
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }

        var result = FolderImportResult()
        let found = await Task.detached(priority: .userInitiated) { Self.findPDFs(in: root) }.value
        result.notabilityFiles = found.notabilityFiles
        let rootParts = root.standardizedFileURL.pathComponents

        for (number, file) in found.pdfs.enumerated() {
            progress(number + 1, found.pdfs.count)
            let title = file.deletingPathExtension().lastPathComponent
            let parts = Array(file.deletingLastPathComponent().standardizedFileURL.pathComponents.dropFirst(rootParts.count))
            let folderID = subjectForImport(parts: parts, rootName: root.lastPathComponent, created: &result.subjects)
            if notes.contains(where: { $0.title == title && $0.folderID == folderID }) {
                result.alreadyHere += 1
                continue
            }
            // Reading through a file coordinator downloads it from iCloud if needed (off the main thread).
            guard let local = await Task.detached(priority: .userInitiated, operation: { Self.localCopy(of: file) }).value else {
                result.failed.append(file.lastPathComponent)
                continue
            }
            defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
            guard var meta = importPDF(at: local, folderID: folderID) else {
                result.failed.append(file.lastPathComponent)
                continue
            }
            let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            meta.createdAt = values?.creationDate ?? meta.createdAt
            meta.modifiedAt = values?.contentModificationDate ?? meta.modifiedAt
            update(meta)
            result.notes += 1
            await Task.yield()
        }
        refreshStudyStats()
        return result
    }

    private static func findPDFs(in root: URL) -> (pdfs: [URL], notabilityFiles: Int) {
        var pdfs: [URL] = []
        var notability = 0
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return ([], 0) }
        for case let url as URL in enumerator {
            var name = url.lastPathComponent
            // Not downloaded from iCloud yet: ".Lecture 3.pdf.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
            } else if name.hasPrefix(".") {
                continue
            }
            let real = url.deletingLastPathComponent().appendingPathComponent(name)
            switch real.pathExtension.lowercased() {
            case "pdf": pdfs.append(real)
            case "note": notability += 1
            default: break
            }
        }
        return (pdfs.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, notability)
    }

    private static func localCopy(of file: URL) -> URL? {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        let target = folder.appendingPathComponent(file.lastPathComponent)
        var copied = false
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &error) { url in
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            copied = (try? fm.copyItem(at: url, to: target)) != nil
        }
        if !copied { try? fm.removeItem(at: folder) }
        return copied ? target : nil
    }

    /// The subject a file goes into, from the folders it's in (made if it doesn't exist yet).
    private func subjectForImport(parts: [String], rootName: String, created: inout Int) -> UUID? {
        let subjectName: String
        var dividerName: String?
        if parts.isEmpty {
            // Files straight inside the chosen folder: the folder is the subject (but not the
            // top "Notability" backup folder itself).
            guard rootName.lowercased() != "notability" else { return nil }
            subjectName = rootName
        } else {
            subjectName = parts[parts.count - 1]
            if parts.count >= 2 { dividerName = parts[0] }
        }
        if subjectName.lowercased() == "unfiled" { return nil }
        if let existing = folders.first(where: { $0.name.compare(subjectName, options: .caseInsensitive) == .orderedSame }) {
            return existing.id
        }
        var dividerID: UUID?
        if let name = dividerName {
            dividerID = dividers.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame })?.id
                ?? addDivider(named: name)?.id
        }
        guard let folder = addFolder(named: subjectName, dividerID: dividerID) else { return nil }
        created += 1
        return folder.id
    }

    // MARK: Study time

    func refreshStudyStats() {
        let items = notes.map { ($0.id, paths(for: $0.id)) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var result: [UUID: StudySummary] = [:]
            for (id, paths) in items {
                result[id] = ActivityStore.summary(paths: paths)
            }
            DispatchQueue.main.async { self?.study = result }
        }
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
        folders(in: dividerID).compactMap { lastTouched(folderID: $0.id) }.max()
    }

    // MARK: Search

    /// Reads the handwriting in every note that isn't indexed yet, quietly in the background.
    /// Notes that are already up to date are skipped in a few milliseconds.
    func indexLibraryInBackground() {
        for meta in notes.sorted(by: { $0.modifiedAt > $1.modifiedAt }) where meta.id != openNoteID {
            SearchIndexer.shared.indexFromDisk(meta: meta, paths: paths(for: meta.id))
        }
    }

    /// Why a note matches the search (title, a line of handwriting, typed or PDF text), or nil.
    func searchHit(for meta: NoteMeta, query: SearchQuery) -> SearchHit? {
        guard !query.isEmpty else { return nil }
        let corpus = corpus(for: meta)
        guard corpus.matches(query) else { return nil }
        let inTitle = query.tokens.allSatisfy { token in
            corpus.titleWords.contains { SearchQuery.match(token: token, word: $0) }
        }
        if !inTitle, let line = corpus.bestLine(for: query) {
            return SearchHit(snippet: line.text, source: line.source, page: line.page)
        }
        return SearchHit(snippet: nil, source: .title, page: 0)
    }

    private func corpus(for meta: NoteMeta) -> SearchCorpus {
        if let cached = corpusCache[meta.id], cached.modifiedAt == meta.modifiedAt { return cached }
        let corpus = SearchCorpus(meta: meta, index: SearchIndexer.shared.index(noteID: meta.id, paths: paths(for: meta.id)))
        corpusCache[meta.id] = corpus
        return corpus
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
