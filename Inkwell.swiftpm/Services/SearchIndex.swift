import UIKit
import PDFKit
import Vision

// MARK: - Stored index (search.json in each note's folder)

/// One recognised word and where it sits on the page (page points, top-left origin).
struct IndexedWord: Codable, Equatable {
    var t: String
    var r: [Float]

    init(text: String, rect: CGRect) {
        t = text
        r = [Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)]
    }

    var rect: CGRect {
        guard r.count == 4 else { return .zero }
        return CGRect(x: CGFloat(r[0]), y: CGFloat(r[1]), width: CGFloat(r[2]), height: CGFloat(r[3]))
    }
}

struct IndexedPage: Codable {
    /// Fingerprint of the ink this was read from; when the ink changes the page is read again.
    var fingerprint: String
    /// When the ink was captured, so an older reading never replaces a newer one.
    var stamp: Double
    /// Handwriting, line by line, top to bottom.
    var lines: [[IndexedWord]]
    /// Text of an imported PDF page (nil for Inkwell's own paper).
    var pdfText: String?
    /// Imported pages with no text inside (scans, notes exported from Notability or GoodNotes):
    /// what Vision read off the page picture. Empty once read and nothing was found.
    var pdfLines: [[IndexedWord]]? = nil

    /// An imported page whose PDF has (almost) no text and hasn't been read as a picture yet.
    var needsPictureReading: Bool {
        pdfLines == nil && (pdfText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count < 20
    }
}

struct NoteSearchIndex: Codable {
    var version = 1
    var pages: [String: IndexedPage] = [:]

    // Normalised picture coordinates survive moves, resizes and transfers between pages.
    var photos: [String: [[IndexedWord]]]? = nil

    func photoLines(_ object: PageObject) -> [[IndexedWord]] {
        guard let lines = photos?[object.id.uuidString] else { return [] }
        let frame = object.frame
        return lines.map { line in line.map { word in
            let box = word.rect
            return IndexedWord(text: word.t, rect: CGRect(x: frame.minX + box.minX * frame.width,
                y: frame.minY + box.minY * frame.height, width: box.width * frame.width, height: box.height * frame.height))
        } }
    }

    func page(_ id: UUID) -> IndexedPage? { pages[id.uuidString] }
}

enum SearchSource {
    case title, file, handwriting, typed, pdf, photo

    var label: String {
        switch self {
        case .title: return "Title"
        case .file: return "Filename"
        case .photo: return "Photo"
        case .handwriting: return "Handwriting"
        case .typed: return "Typed text"
        case .pdf: return "PDF text"
        }
    }

    var symbol: String {
        switch self {
        case .title: return "textformat"
        case .file: return "doc"
        case .photo: return "photo"
        case .handwriting: return "scribble"
        case .typed: return "character.cursor.ibeam"
        case .pdf: return "doc.text"
        }
    }
}

// MARK: - Matching

/// What you typed, split into words. Every word has to be found; handwriting gets a little
/// leeway (one wrong letter in longer words) because recognition isn't perfect.
struct SearchQuery {
    let text: String
    let tokens: [String]

    init(_ text: String) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        tokens = SearchQuery.words(in: text)
    }

    var isEmpty: Bool { tokens.isEmpty }

    static func normalize(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    static func words(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map(normalize)
            .filter { !$0.isEmpty }
    }

    /// Search file names as well as display names. WME02_01, WME02-01 and
    /// WME0201 should all be reachable without guessing the original punctuation.
    func nameHit(in note: NoteMeta) -> SearchHit? {
        guard !isEmpty else { return nil }
        if matchesName(note.title) { return SearchHit(snippet: nil, source: .title, page: 0) }
        if let file = note.origin?.fileName, !file.isEmpty, matchesName(file) {
            return SearchHit(snippet: file, source: .file, page: 0)
        }
        return nil
    }

    func matchesName(_ name: String) -> Bool {
        guard !tokens.isEmpty else { return false }
        let words = Self.words(in: name)
        let compact = words.joined()
        return compact.contains(tokens.joined()) || tokens.allSatisfy { token in
            words.contains { $0.contains(token) } || (token.count > 2 && compact.contains(token))
        }
    }

    /// Does this (normalised) word match any of the query's words?
    func matches(word: String) -> Bool {
        tokens.contains { Self.match(token: $0, word: word) }
    }

    static func match(token: String, word: String) -> Bool {
        if word.contains(token) { return true }
        guard token.count >= 5, !token.contains(where: { $0.isNumber }), abs(word.count - token.count) <= 1 else { return false }
        return editDistanceIsAtMostOne(Array(token), Array(word))
    }

    private static func editDistanceIsAtMostOne(_ a: [Character], _ b: [Character]) -> Bool {
        var i = 0, j = 0, edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] {
                i += 1
                j += 1
                continue
            }
            edits += 1
            if edits > 1 { return false }
            if a.count > b.count {
                i += 1
            } else if b.count > a.count {
                j += 1
            } else {
                i += 1
                j += 1
            }
        }
        return edits + (a.count - i) + (b.count - j) <= 1
    }
}

/// Everything searchable in one note, pre-normalised so typing in the search box stays instant.
struct SearchCorpus {
    struct Line {
        let text: String
        let words: [String]
        let source: SearchSource
        let page: Int
    }

    let lines: [Line]
    let titleWords: [String]

    init(meta: NoteMeta, index: NoteSearchIndex) {
        var lines: [Line] = []
        for (number, info) in meta.pages.enumerated() {
            if let page = index.page(info.id) {
                for line in page.lines + (page.pdfLines ?? []) {
                    let text = line.map { $0.t }.joined(separator: " ")
                    lines.append(Line(text: text, words: line.map { SearchQuery.normalize($0.t) }, source: .handwriting, page: number))
                }
                if let pdf = page.pdfText {
                    for raw in pdf.components(separatedBy: .newlines) {
                        let text = raw.trimmingCharacters(in: .whitespaces)
                        guard !text.isEmpty else { continue }
                        lines.append(Line(text: text, words: SearchQuery.words(in: text), source: .pdf, page: number))
                    }
                }
            }
            for object in meta.objects where object.pageID == info.id && object.kind == .image {
                for line in index.photos?[object.id.uuidString] ?? [] {
                    let text = line.map(\.t).joined(separator: " ")
                    lines.append(Line(text: text, words: SearchQuery.words(in: text), source: .photo, page: number))
                }
            }
            for object in meta.objects where object.pageID == info.id && object.kind == .text {
                for raw in object.text.components(separatedBy: .newlines) {
                    let text = raw.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    lines.append(Line(text: text, words: SearchQuery.words(in: text), source: .typed, page: number))
                }
            }
        }
        self.lines = lines
        titleWords = SearchQuery.words(in: meta.title + " " + (meta.origin?.fileName ?? ""))
    }

    /// Every word you typed is found somewhere in the note (title included).
    func matches(_ query: SearchQuery) -> Bool {
        query.tokens.allSatisfy { token in
            titleWords.contains { $0.contains(token) }
                || lines.contains { line in line.words.contains { SearchQuery.match(token: token, word: $0) } }
        }
    }

    /// The line that best shows why the note matched.
    func bestLine(for query: SearchQuery) -> Line? {
        var best: Line?
        var bestScore = 0
        for line in lines {
            let score = query.tokens.filter { token in line.words.contains { SearchQuery.match(token: token, word: $0) } }.count
            if score > bestScore {
                best = line
                bestScore = score
                if score == query.tokens.count { break }
            }
        }
        return best
    }
}

struct SearchHit {
    let snippet: String?
    let source: SearchSource
    let page: Int
}

/// Run potentially long PDF/handwriting searches away from the SwiftUI render pass.
/// A cancelled query never replaces a newer result.
actor LibraryContentSearch {
    private struct Cached {
        let meta: NoteMeta
        let corpus: SearchCorpus
    }
    private var cache: [UUID: Cached] = [:]

    func invalidate(_ id: UUID?) {
        if let id = id { cache[id] = nil } else { cache.removeAll() }
    }

    func results(_ query: SearchQuery, notes: [(NoteMeta, NotePaths)]) -> [UUID: SearchHit] {
        var hits: [UUID: SearchHit] = [:]
        for (meta, paths) in notes {
            if Task.isCancelled { break }
            if query.nameHit(in: meta) != nil { continue }
            let corpus: SearchCorpus
            if let cached = cache[meta.id], cached.meta == meta {
                corpus = cached.corpus
            } else {
                let index = SearchIndexer.shared.index(noteID: meta.id, paths: paths)
                corpus = SearchCorpus(meta: meta, index: index)
                cache[meta.id] = Cached(meta: meta, corpus: corpus)
            }
            if corpus.matches(query), let line = corpus.bestLine(for: query) {
                hits[meta.id] = SearchHit(snippet: line.text, source: line.source, page: line.page)
            }
        }
        return hits
    }
}

// MARK: - Indexer

/// Reads handwriting on the iPad (Apple Vision, nothing leaves the device) in the background,
/// one page at a time, and keeps each note's search index up to date.
final class SearchIndexer {
    static let shared = SearchIndexer()
    /// Posted on the main thread; `userInfo["note"]` is the note's UUID.
    static let didUpdate = Notification.Name("InkwellSearchIndexDidUpdate")

    struct PageJob {
        let pageID: UUID
        let pageSize: CGSize
        let strokes: [InkStroke]
        /// Index of the page in base.pdf when its PDF text should be read (imported pages).
        let pdfIndex: Int?
        let stamp: Double
        var photoIDs: [UUID] = []
    }

    private let state = DispatchQueue(label: "inkwell.search.state")
    private let work = DispatchQueue(label: "inkwell.search.work", qos: .utility)
    private var cache: [UUID: NoteSearchIndex] = [:]
    private var pending: [UUID: Int] = [:]
    private struct DiskRequest {
        let meta: NoteMeta
        let paths: NotePaths
        let urgent: Bool
    }
    private struct DeferredPages {
        let paths: NotePaths
        var jobs: [UUID: PageJob]
        var urgent: Bool
    }
    private var diskRequests: [UUID: DiskRequest] = [:]
    private var queuedDisk = Set<UUID>()
    private var checkedRevision: [UUID: Date] = [:]
    private var deferredPages: [UUID: DeferredPages] = [:]
    private var urgentNotes = Set<UUID>()
    private var energyObserver: NSObjectProtocol?

    init() {
        _ = EnergyPolicy.shared
        energyObserver = NotificationCenter.default.addObserver(forName: EnergyPolicy.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.resumeDeferredWork()
        }
    }

    deinit {
        if let energyObserver = energyObserver { NotificationCenter.default.removeObserver(energyObserver) }
    }

    /// The note's index (loaded from disk the first time).
    func index(noteID: UUID, paths: NotePaths) -> NoteSearchIndex {
        state.sync { () -> NoteSearchIndex in
            if let cached = cache[noteID] { return cached }
            var loaded = NoteSearchIndex()
            if let data = try? Data(contentsOf: paths.searchIndex),
               let decoded = try? JSONDecoder().decode(NoteSearchIndex.self, from: data) {
                loaded = decoded
            }
            cache[noteID] = loaded
            return loaded
        }
    }

    func isBusy(noteID: UUID) -> Bool {
        state.sync { (pending[noteID] ?? 0) > 0 }
    }

    var isBusy: Bool {
        state.sync { pending.values.contains { $0 > 0 } }
    }

    func forget(noteID: UUID) {
        state.sync {
            cache[noteID] = nil
            checkedRevision[noteID] = nil
            diskRequests[noteID] = nil
            deferredPages[noteID] = nil
            urgentNotes.remove(noteID)
        }
    }

    /// Throws away a note's readings so every page is read again.
    func reset(noteID: UUID, paths: NotePaths) {
        state.sync {
            cache[noteID] = NoteSearchIndex()
            checkedRevision[noteID] = nil
            deferredPages[noteID] = nil
            try? FileManager.default.removeItem(at: paths.searchIndex)
        }
    }

    /// Reads the given pages (skipping any whose ink hasn't changed).
    func submit(noteID: UUID, paths: NotePaths, jobs: [PageJob], urgent: Bool) {
        guard !jobs.isEmpty else { return }
        guard EnergyPolicy.shared.snapshot.allowsRecognition(urgent: urgent) else {
            deferPages(noteID: noteID, paths: paths, jobs: jobs, urgent: urgent)
            return
        }
        begin(noteID)
        work.async(qos: urgent ? .userInitiated : .utility) {
            self.process(noteID: noteID, paths: paths, jobs: jobs, pdf: nil, urgent: urgent)
        }
    }

    /// Indexes a note straight from disk (notes that aren't open). Up-to-date notes are skipped quickly.
    func indexFromDisk(meta: NoteMeta, paths: NotePaths, urgent: Bool = false) {
        if urgent {
            let waiting = state.sync { () -> DeferredPages? in
                urgentNotes.insert(meta.id)
                return deferredPages.removeValue(forKey: meta.id)
            }
            if let waiting = waiting { submit(noteID: meta.id, paths: waiting.paths, jobs: Array(waiting.jobs.values), urgent: true) }
        }
        let allowed = EnergyPolicy.shared.snapshot.allowsRecognition(urgent: urgent)
        let enqueue = state.sync { () -> Bool in
            guard checkedRevision[meta.id] != meta.modifiedAt else {
                diskRequests[meta.id] = nil
                if (pending[meta.id] ?? 0) == 0, deferredPages[meta.id] == nil { urgentNotes.remove(meta.id) }
                return false
            }
            let requested = urgent || diskRequests[meta.id]?.urgent == true
            diskRequests[meta.id] = DiskRequest(meta: meta, paths: paths, urgent: requested)
            guard allowed, queuedDisk.insert(meta.id).inserted else { return false }
            return true
        }
        guard enqueue else {
            // A power notification may have arrived just before the request was recorded.
            if !allowed, EnergyPolicy.shared.snapshot.allowsRecognition(urgent: urgent) {
                indexFromDisk(meta: meta, paths: paths, urgent: urgent)
            }
            return
        }
        work.async(qos: urgent ? .userInitiated : .utility) {
            let request = self.state.sync { () -> DiskRequest? in
                guard let request = self.diskRequests[meta.id],
                      EnergyPolicy.shared.snapshot.allowsRecognition(urgent: request.urgent) else {
                    self.queuedDisk.remove(meta.id)
                    return nil
                }
                return self.diskRequests.removeValue(forKey: meta.id)
            }
            guard let request = request else { return }
            self.begin(meta.id)
            self.indexFromDiskNow(meta: request.meta, paths: request.paths, urgent: request.urgent)
            let next = self.state.sync { () -> DiskRequest? in
                self.checkedRevision[meta.id] = request.meta.modifiedAt
                self.queuedDisk.remove(meta.id)
                return self.diskRequests[meta.id]
            }
            if let next = next { self.indexFromDisk(meta: next.meta, paths: next.paths, urgent: next.urgent) }
        }
    }

    /// Merge by page so a long Low Power Mode session keeps only the newest ink snapshot.
    private func deferPages(noteID: UUID, paths: NotePaths, jobs: [PageJob], urgent: Bool) {
        state.sync {
            var request = deferredPages[noteID] ?? DeferredPages(paths: paths, jobs: [:], urgent: urgent)
            request.urgent = request.urgent || urgent
            for job in jobs where (request.jobs[job.pageID]?.stamp ?? -.infinity) <= job.stamp {
                request.jobs[job.pageID] = job
            }
            deferredPages[noteID] = request
        }
        if EnergyPolicy.shared.snapshot.allowsRecognition(urgent: urgent) { resumeDeferredWork() }
    }

    private func resumeDeferredWork() {
        let policy = EnergyPolicy.shared.snapshot
        let ready = state.sync { () -> ([DiskRequest], [(UUID, DeferredPages)]) in
            let disks = diskRequests.values.filter { policy.allowsRecognition(urgent: $0.urgent) }
            let pages = deferredPages.filter { policy.allowsRecognition(urgent: $0.value.urgent) }
            for id in pages.keys { deferredPages[id] = nil }
            return (disks, pages.map { ($0.key, $0.value) })
        }
        for disk in ready.0 { indexFromDisk(meta: disk.meta, paths: disk.paths, urgent: disk.urgent) }
        for (id, request) in ready.1 { submit(noteID: id, paths: request.paths, jobs: Array(request.jobs.values), urgent: request.urgent) }
    }

    private func begin(_ noteID: UUID) {
        state.sync { pending[noteID, default: 0] += 1 }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdate, object: nil, userInfo: ["note": noteID])
        }
    }

    private func indexFromDiskNow(meta: NoteMeta, paths: NotePaths, urgent: Bool) {
        let current = index(noteID: meta.id, paths: paths)
        let indexDate = Self.modified(paths.searchIndex)
        var jobs: [PageJob] = []
        var document: PDFDocument?

        let photos = Dictionary(grouping: meta.objects.filter { $0.kind == .image }, by: \.pageID)
        for (number, info) in meta.pages.enumerated() {
            let missing = (photos[info.id] ?? []).map(\.id).filter { current.photos?[$0.uuidString] == nil }
            let inkDate = Self.modified(paths.ink(info.id)) ?? Self.modified(paths.drawing(info.id))
            let entry = current.page(info.id)
            let needsPDF = info.kind == .imported && info.sourcePhotoID == nil && (entry?.pdfText == nil || entry?.needsPictureReading == true)
            if missing.isEmpty, let entry = entry, !needsPDF, let indexDate = indexDate {
                let inkIsOlder = (inkDate ?? .distantPast) <= indexDate
                let stillAccurate = inkDate != nil || entry.lines.isEmpty
                if inkIsOlder && stillAccurate { continue }
            }
            if missing.isEmpty && entry == nil && inkDate == nil && !needsPDF { continue }   // blank page

            if document == nil { document = PDFDocument(url: paths.pdf) }
            let size = document?.page(at: number)?.bounds(for: .cropBox).size ?? meta.pageSize.size
            jobs.append(PageJob(
                pageID: info.id,
                pageSize: size,
                strokes: InkStorage.load(pageID: info.id, paths: paths),
                pdfIndex: info.kind == .imported && info.sourcePhotoID == nil ? number : nil,
                stamp: inkDate?.timeIntervalSinceReferenceDate ?? 0, photoIDs: missing
            ))
        }
        process(noteID: meta.id, paths: paths, jobs: jobs, pdf: document, urgent: urgent)
    }

    private func process(noteID: UUID, paths: NotePaths, jobs: [PageJob], pdf: PDFDocument?, urgent: Bool) {
        let current = index(noteID: noteID, paths: paths)
        var document = pdf
        var results: [(String, IndexedPage)] = []
        var photos: [String: [[IndexedWord]]] = [:]

        var remaining: [PageJob] = []
        for (offset, job) in jobs.enumerated() {
            let requested = urgent || state.sync { urgentNotes.contains(noteID) }
            // Stop between pages when drawing or power conditions change. A running Vision
            // request finishes normally; already completed pages are written in one batch.
            if !EnergyPolicy.shared.snapshot.allowsRecognition(urgent: requested) {
                remaining = Array(jobs[offset...])
                break
            }
            for id in job.photoIDs where current.photos?[id.uuidString] == nil {
                autoreleasepool {
                    guard let image = UIImage(contentsOfFile: paths.image(id).path),
                          let cg = image.cgImage else { return }
                    photos[id.uuidString] = Self.readText(in: cg, area: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
            }
            let key = job.pageID.uuidString
            var page = current.pages[key]
            if let existing = page, existing.stamp > job.stamp { continue }
            var changed = false

            let fingerprint = Self.fingerprint(job.strokes)
            if page?.fingerprint != fingerprint {
                let lines = autoreleasepool { Self.recognize(job.strokes, pageSize: job.pageSize) }
                page = IndexedPage(fingerprint: fingerprint, stamp: job.stamp, lines: lines, pdfText: page?.pdfText, pdfLines: page?.pdfLines)
                changed = true
            }
            if let number = job.pdfIndex, page?.pdfText == nil || page?.needsPictureReading == true {
                if document == nil { document = PDFDocument(url: paths.pdf) }
                let pdfPage = document?.page(at: number)
                let text = page?.pdfText ?? pdfPage?.string ?? ""
                var pictureLines: [[IndexedWord]]?
                if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20, let pdfPage = pdfPage {
                    pictureLines = autoreleasepool { Self.readPicture(of: pdfPage, pageSize: job.pageSize) }
                }
                if page == nil {
                    page = IndexedPage(fingerprint: fingerprint, stamp: job.stamp, lines: [], pdfText: text, pdfLines: pictureLines)
                } else {
                    page?.pdfText = text
                    page?.pdfLines = pictureLines
                }
                changed = true
            }
            if changed, let page = page { results.append((key, page)) }
        }

        let updated = state.sync { () -> NoteSearchIndex? in
            pending[noteID] = max(0, (pending[noteID] ?? 1) - 1)
            guard !results.isEmpty || !photos.isEmpty else { return nil }
            var index = cache[noteID] ?? current
            if !photos.isEmpty {
                if index.photos == nil { index.photos = [:] }
                index.photos?.merge(photos) { _, latest in latest }
            }
            for (key, page) in results {
                if let existing = index.pages[key], existing.stamp > page.stamp { continue }
                index.pages[key] = page
            }
            cache[noteID] = index
            return index
        }
        if let updated = updated, FileManager.default.fileExists(atPath: paths.dir.path),
           let data = try? JSONEncoder().encode(updated) {
            try? data.write(to: paths.searchIndex, options: .atomic)
        }
        if !remaining.isEmpty {
            let requested = urgent || state.sync { urgentNotes.contains(noteID) }
            submit(noteID: noteID, paths: paths, jobs: remaining, urgent: requested)
        } else {
            state.sync { _ = urgentNotes.remove(noteID) }
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdate, object: nil, userInfo: ["note": noteID])
        }
    }

    // MARK: Reading handwriting

    static func fingerprint(_ strokes: [InkStroke]) -> String {
        var points = 0
        var latest: Double = 0
        var checksum: Double = 0
        for stroke in strokes where stroke.kind != .highlighter {
            points += stroke.points.count
            latest = max(latest, stroke.time)
            if let first = stroke.points.first?.location, let last = stroke.points.last?.location {
                checksum += Double(first.x + first.y * 3 + last.x * 7 + last.y * 11)
            }
        }
        return "\(strokes.count):\(points):\(Int(latest)):\(Int(checksum))"
    }

    /// Renders the ink black on white (cropped to the writing) and reads it with Vision.
    static func recognize(_ strokes: [InkStroke], pageSize: CGSize) -> [[IndexedWord]] {
        let ink = strokes.filter { $0.kind != .highlighter && !$0.points.isEmpty }
        guard !ink.isEmpty else { return [] }

        let pageRect = CGRect(origin: .zero, size: pageSize)
        var area = ink.reduce(CGRect.null) { box, stroke in
            let width = CGFloat(stroke.width)
            return box.union(InkGeometry.pointBounds(stroke).insetBy(dx: -width, dy: -width))
        }
        area = area.insetBy(dx: -16, dy: -16).intersection(pageRect)
        guard !area.isNull, area.width > 4, area.height > 4 else { return [] }

        let scale = min(4, max(1.5, 2400 / max(area.width, area.height)))
        let size = CGSize(width: (area.width * scale).rounded(.up), height: (area.height * scale).rounded(.up))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -area.minX, y: -area.minY)
            cg.setFillColor(UIColor.black.cgColor)
            for stroke in ink {
                cg.addPath(InkGeometry.path(for: stroke))
                cg.fillPath()
            }
        }
        guard let cgImage = image.cgImage else { return [] }
        return readText(in: cgImage, area: area)
    }

    /// Reads an imported page that has no text inside it, from a picture of the page.
    static func readPicture(of page: PDFPage, pageSize: CGSize) -> [[IndexedWord]] {
        let picture = NoteExporter.thumbnail(
            page: page, strokes: [], objects: [],
            paths: NotePaths(dir: FileManager.default.temporaryDirectory),
            width: 2000, pixelScale: 1
        )
        guard let cgImage = picture.cgImage else { return [] }
        return readText(in: cgImage, area: CGRect(origin: .zero, size: pageSize))
    }

    /// Vision text reading. `area` is the part of the page (in page points) the picture shows.
    private static func readText(in cgImage: CGImage, area: CGRect) -> [[IndexedWord]] {
        let request = VNRecognizeTextRequest()
        request.preferBackgroundProcessing = true
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.004
        do {
            try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
            return []
        }

        func toPage(_ box: CGRect) -> CGRect {
            CGRect(
                x: area.minX + box.minX * area.width,
                y: area.minY + (1 - box.maxY) * area.height,
                width: box.width * area.width,
                height: box.height * area.height
            )
        }

        let observations = (request.results ?? []).sorted {
            abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01
                ? $0.boundingBox.midY > $1.boundingBox.midY
                : $0.boundingBox.minX < $1.boundingBox.minX
        }
        var lines: [[IndexedWord]] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            var words: [IndexedWord] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
                guard let word = word else { return }
                let box = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                words.append(IndexedWord(text: word, rect: toPage(box)))
            }
            if !words.isEmpty { lines.append(words) }
        }
        return lines
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
