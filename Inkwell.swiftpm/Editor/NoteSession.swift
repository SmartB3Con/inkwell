import SwiftUI
import PDFKit
import Combine

enum ZoomPreset {
    case fitWidth
    case fitPage
    case percent(CGFloat)
}

struct InkSelectionInfo: Equatable {
    var pageID: UUID
    var count: Int
}

/// Which page the replay sheet is showing.
struct ReplayTarget: Identifiable {
    let id: UUID
    /// Play every page you wrote on, one after another, in the order you wrote them.
    var wholeNote = false
}

/// One open note. Owns the PDF document, per-page vector ink, page objects, undo and saving.
/// It is also the PDFView overlay provider: every page gets a `PageOverlayView`.
final class NoteSession: NSObject, ObservableObject, PDFPageOverlayViewProvider, UIPencilInteractionDelegate, InkCanvasDelegate, UIGestureRecognizerDelegate {

    // MARK: Published state (changes rarely – frequent values live in `chrome`)

    @Published var meta: NoteMeta
    @Published private(set) var selectedObjectID: UUID?
    @Published private(set) var inkSelection: InkSelectionInfo?
    @Published var showPaperPicker = false
    @Published var conversion: ConversionRequest?
    @Published var isBusy = false
    @Published var busyMessage = ""

    @Published var chatGPTRequest: ChatGPTRequest?
    @Published var showChatGPT = false
    @Published var replayTarget: ReplayTarget?
    /// The version history side pane, and the old version being looked at (shown over the note).
    @Published var showVersions = false
    @Published var previewVersion: NoteVersion?
    /// Set after restoring a version: the editor closes and the note reopens fresh.
    @Published var reopenRequested = false

    let chrome = EditorChrome()
    let thumbs = ThumbnailStore()
    let tools = ToolState()
    let timer = StudyTimer.shared
    let search = NoteSearch()
    let activity: ActivityStore
    let tracker: EngagementTracker
    let history = UndoManager()
    let store: NoteStore
    let paths: NotePaths
    let document: PDFDocument
    weak var pdfView: PDFView?
    lazy var chatGPT = ChatGPTBridge()

    // MARK: Private state

    private var strokes: [UUID: [InkStroke]] = [:]
    private var overlays: [UUID: PageOverlayView] = [:]
    private var dirtyInk = Set<UUID>()
    private var pendingThumbs = Set<UUID>()
    private var pdfDirty = false
    private var metaDirty = false
    private var unpublishedChanges = false
    private var renderScale: CGFloat = UIScreen.main.scale * 1.5
    private var externallyErasing: [InkCanvasView] = []
    private var historyStarted = Set<UUID>()
    private var isRestoring = false
    private var lastVersionDate: Date?
    private var changedSinceVersion = false
    /// Last edit in this session (the library's "modified" date is only written on save).
    private(set) var lastEdited: Date?

    // Study time
    private var engagementClock: Timer?
    private var lastHoverReport: CFTimeInterval = 0
    private weak var hoverMoveCanvas: InkCanvasView?
    private var activitySavedAt: Double = 0

    // A note you've just created and leave without changing anything is deleted on close.
    private let openedMeta: NoteMeta
    private var contentEdited = false
    private var finished = false
    private var isVisible = true
    private(set) var discarded = false

    // Writing across the page border: the page currently continuing the stroke, and every page it reached.
    private weak var carryTarget: InkCanvasView?
    private var carriedCanvases: [InkCanvasView] = []
    /// A Pencil / finger is on the page right now.
    private var inputActive = false
    /// Writing pace for the gauge in the top bar.
    let strokeMeter = StrokeMeter()
    /// The page that touch is on.
    private weak var activeCanvas: InkCanvasView?
    /// Pages added while you write; checked once they're on screen (they must take ink straight away).
    private var unverifiedPages = Set<UUID>()
    private var repairWork: DispatchWorkItem?

    // Search
    private var searchDirty = Set<UUID>()
    private var indexWork: DispatchWorkItem?
    private var searchHighlights: [UUID: [CGRect]] = [:]
    private var currentHighlight: (pageID: UUID, rect: CGRect)?
    private var jumpToFirstMatch = false

    private let saveQueue = DispatchQueue(label: "inkwell.save", qos: .utility)
    private var saveWork: DispatchWorkItem?
    private var thumbWork: DispatchWorkItem?
    private var hudWork: DispatchWorkItem?
    private var sharpenWork: DispatchWorkItem?

    private var cancellables = Set<AnyCancellable>()
    private var viewCancellables = Set<AnyCancellable>()
    private let imageCache = NSCache<NSString, UIImage>()

    // MARK: Init

    init(meta: NoteMeta, store: NoteStore) {
        let paths = store.paths(for: meta.id)
        let prepared = NoteSession.prepareDocument(meta: meta, paths: paths)
        self.store = store
        self.paths = paths
        self.document = prepared.document
        self.meta = prepared.meta
        self.pdfDirty = prepared.repaired
        self.metaDirty = prepared.repaired
        let activity = ActivityStore(paths: paths)
        self.activity = activity
        self.tracker = EngagementTracker(activity: activity)
        self.openedMeta = prepared.meta
        super.init()
        lastVersionDate = VersionStore.list(paths: paths).first?.date
        chrome.pageCount = document.pageCount
        history.levelsOfUndo = 200
        showPaperPicker = isBlankNewNote()
        subscribe()
        startEngagementClock()
        startSpeedrunClock()
        store.openNoteID = meta.id
        // Reads any handwriting that isn't indexed yet (notes from before search existed).
        SearchIndexer.shared.indexFromDisk(meta: self.meta, paths: paths)
    }

    deinit {
        engagementClock?.invalidate()
        if store.openNoteID == meta.id { store.openNoteID = nil }
    }

    private static func prepareDocument(meta: NoteMeta, paths: NotePaths) -> (document: PDFDocument, meta: NoteMeta, repaired: Bool) {
        var meta = meta
        var repaired = false
        let document: PDFDocument

        if let loaded = PDFDocument(url: paths.pdf), loaded.pageCount > 0 {
            document = loaded
        } else {
            let data = PaperRenderer.pdfData(style: meta.paperStyle, color: meta.paperColor, size: meta.pageSize.size)
            if let generated = PDFDocument(data: data), generated.pageCount > 0 {
                document = generated
            } else {
                let fallback = PDFDocument()
                fallback.insert(PDFPage(), at: 0)
                document = fallback
            }
            meta.pages = [PageInfo(id: UUID(), kind: .template)]
            repaired = true
        }

        if meta.pages.count > document.pageCount {
            meta.pages = Array(meta.pages.prefix(document.pageCount))
            repaired = true
        }
        while meta.pages.count < document.pageCount {
            meta.pages.append(PageInfo(id: UUID(), kind: .imported))
            repaired = true
        }
        return (document, meta, repaired)
    }

    private func isBlankNewNote() -> Bool {
        guard meta.pages.count == 1, meta.pages[0].kind == .template, meta.objects.isEmpty else { return false }
        return ink(for: meta.pages[0].id).isEmpty
    }

    private func subscribe() {
        tools.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyTools() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                guard let self = self, !self.finished else { return }
                self.tools.endSqueeze()
                self.squeezeRouter.reset()
                self.hoverMoveCanvas?.finishHoverMove()
                self.hoverMoveCanvas = nil
                self.pauseRuntime()
                self.tracker.pause()
                self.rememberPage()
                self.saveNow(final: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self = self, !self.finished else { return }
                self.resumeRuntime()
            }
            .store(in: &cancellables)

        search.$query
            .removeDuplicates()
            .debounce(for: .milliseconds(160), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.updateSearchResults(resetPosition: true) }
            .store(in: &cancellables)

        search.$isActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.searchActivationChanged(active) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: SearchIndexer.didUpdate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self = self, notification.userInfo?["note"] as? UUID == self.meta.id else { return }
                self.searchIndexChanged()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: EnergyPolicy.didChange)
            .sink { [weak self] _ in
                guard let self = self, !self.finished, self.isVisible,
                      EnergyPolicy.shared.snapshot.allowsAutomaticWork else { return }
                self.indexDirtyPages(urgent: false)
            }
            .store(in: &cancellables)
    }

    func attach(pdfView: PDFView) {
        self.pdfView = pdfView
        viewCancellables.removeAll()
        let center = NotificationCenter.default

        center.publisher(for: .PDFViewPageChanged, object: pdfView)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncPageIndex() }
            .store(in: &viewCancellables)

        center.publisher(for: .PDFViewScaleChanged, object: pdfView)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncZoom() }
            .store(in: &viewCancellables)

        center.publisher(for: .PDFViewVisiblePagesChanged, object: pdfView)
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.verifyNewPages() }
            .store(in: &viewCancellables)

        // Back to the page you were on; opening the note counts as looking at it.
        DispatchQueue.main.async { [weak self] in self?.returnToLastPage() }
    }

    // MARK: Study time (see EngagementTracker for how it's worked out)

    /// The page you're on.
    var currentPageID: UUID? {
        let index = chrome.currentPageIndex
        return index < meta.pages.count ? meta.pages[index].id : nil
    }

    private func engagementKind(for pageID: UUID, writing: Bool) -> EngagementTracker.Kind {
        if meta.pages.first(where: { $0.id == pageID })?.kind == .imported { return .readingPDF }
        return writing ? .writing : .reading
    }

    /// A finger, the Pencil or the pointer at a point in the page view.
    func noteEngagement(at point: CGPoint, in view: PDFView) {
        guard !finished, let page = view.page(for: point, nearest: true) else { return }
        let index = document.index(for: page)
        guard index != NSNotFound, index < meta.pages.count else { return }
        let id = meta.pages[index].id
        tracker.note(engagementKind(for: id, writing: false), pageID: id)
    }

    /// The Pencil hovering over the page (Pencil 2 / Pro on supported iPads).
    @objc func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard let view = recognizer.view as? PDFView else { return }
        switch recognizer.state {
        case .began, .changed:
            if let canvas = hoverMoveCanvas {
                canvas.updateHoverMove(at: canvas.convert(recognizer.location(in: view), from: view))
            }
        default:
            hoverMoveCanvas?.finishHoverMove()
            hoverMoveCanvas = nil
        }
        let now = CACurrentMediaTime()
        guard recognizer.state == .began || now - lastHoverReport > 2 else { return }
        lastHoverReport = now
        noteEngagement(at: recognizer.location(in: view), in: view)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer is UIHoverGestureRecognizer || otherGestureRecognizer is UIHoverGestureRecognizer
    }

    private func noteReading() {
        guard !finished, let id = currentPageID else { return }
        tracker.note(engagementKind(for: id, writing: false), pageID: id)
    }

    private func noteWriting(on pageID: UUID) {
        guard !finished else { return }
        tracker.note(engagementKind(for: pageID, writing: true), pageID: pageID)
    }

    private func startEngagementClock() {
        guard engagementClock == nil, isVisible, !finished, EnergyPolicy.shared.snapshot.isActive else { return }
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.engagementTick() }
        clock.tolerance = 0.1
        RunLoop.main.add(clock, forMode: .common)
        engagementClock = clock
    }

    /// Every second: count the live time (so the page timer moves) and save it now and then.
    private func engagementTick() {
        guard !finished, isVisible, EnergyPolicy.shared.snapshot.isActive else { return }
        tracker.flush()
        // Share one wakeup for engagement and the page's speedrun clock.
        if meta.speedrun != nil { speedrunTick() }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - activitySavedAt > 20, activity.hasUnsavedTime else { return }
        activitySavedAt = now
        activity.save()
    }

    // MARK: Where you were

    private static let lastPagesKey = "Inkwell.lastPage"
    private var returnedToLastPage = false

    /// Remembers the page you were on, so the note reopens there.
    private func rememberPage() {
        guard let id = currentPageID else { return }
        var saved = UserDefaults.standard.dictionary(forKey: Self.lastPagesKey) as? [String: String] ?? [:]
        saved[meta.id.uuidString] = id.uuidString
        UserDefaults.standard.set(saved, forKey: Self.lastPagesKey)
    }

    /// Opens the note on the page you were last on (once the pages are laid out), then starts
    /// counting time on it.
    private func returnToLastPage(attempt: Int = 0) {
        guard !finished else { return }
        guard !returnedToLastPage, !search.isActive,
              let saved = UserDefaults.standard.dictionary(forKey: Self.lastPagesKey) as? [String: String],
              let id = saved[meta.id.uuidString].flatMap(UUID.init(uuidString:)),
              let index = meta.pages.firstIndex(where: { $0.id == id }), index > 0 else {
            noteReading()
            return
        }
        guard let view = pdfView, view.window != nil, view.bounds.height > 0 else {
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.returnToLastPage(attempt: attempt + 1)
                }
            } else {
                noteReading()
            }
            return
        }
        returnedToLastPage = true
        goTo(page: index)
        noteReading()
    }

    // MARK: Closing

    /// Closing the note. A note you created and then left completely untouched is deleted
    /// (only notes made with New Note – imported notes are always kept).
    func finishEditing() {
        guard !finished else { return }
        tools.endSqueeze()
        squeezeRouter.reset()
        hoverMoveCanvas?.finishHoverMove()
        hoverMoveCanvas = nil
        pauseRuntime()
        tracker.pause()
        rememberPage()
        if isUntouchedNewNote() {
            finished = true
            discard()
        } else {
            saveNow(final: true)
            finished = true
        }
        store.freshNotes.remove(meta.id)
    }

    /// The note went off screen (replay over it, or it was replaced): stop the clock and save.
    func suspend() {
        guard !finished else { return }
        isVisible = false
        pauseRuntime()
        tracker.pause()
        rememberPage()
        saveNow(final: true)
    }

    func resume() {
        isVisible = true
        resumeRuntime()
    }

    private func pauseRuntime() {
        engagementClock?.invalidate()
        engagementClock = nil
        stopAutoscroll()
        strokeMeter.stop()
        EnergyPolicy.shared.setWriting(false)
    }

    private func resumeRuntime() {
        guard !finished, isVisible, EnergyPolicy.shared.snapshot.isActive else { return }
        startEngagementClock()
        noteReading()
        startSpeedrunClock()
        indexDirtyPages(urgent: false)
    }

    private func isUntouchedNewNote() -> Bool {
        guard store.freshNotes.contains(meta.id), !contentEdited, isBlankNewNote() else { return false }
        return meta.title == openedMeta.title
            && meta.paperStyle == openedMeta.paperStyle
            && meta.paperColor == openedMeta.paperColor
            && meta.pageSize == openedMeta.pageSize
    }

    private func discard() {
        discarded = true
        saveWork?.cancel()
        indexWork?.cancel()
        saveQueue.sync {}
        let title = meta.title
        store.delete(meta.id)
        store.banner = "Removed the empty note “\(title)”"
    }

    // MARK: Page index & zoom

    private func syncPageIndex() {
        guard let pdfView = pdfView, let page = pdfView.currentPage else { return }
        let index = document.index(for: page)
        if index != NSNotFound, index != chrome.currentPageIndex {
            chrome.currentPageIndex = index
        }
    }

    private func syncZoom() {
        guard let pdfView = pdfView else { return }
        let fit = pdfView.scaleFactorForSizeToFit
        if fit > 0 {
            let percent = Int((pdfView.scaleFactor / fit * 100).rounded())
            if percent != chrome.zoomPercent {
                chrome.zoomPercent = percent
                flashZoomHUD()
            }
        }

        // Once the pinch settles, re-rasterise ink at the new on-screen resolution.
        sharpenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let view = self.pdfView else { return }
            self.renderScale = UIScreen.main.scale * min(max(view.scaleFactor, 1), 3)
            for overlay in self.overlays.values {
                overlay.ink.setRenderScale(self.renderScale)
            }
        }
        sharpenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func flashZoomHUD() {
        if !chrome.showZoomHUD { chrome.showZoomHUD = true }
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.chrome.showZoomHUD = false }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func goTo(page index: Int) {
        guard let page = document.page(at: index) else { return }
        pdfView?.go(to: page)
        chrome.currentPageIndex = index
    }

    func zoom(_ preset: ZoomPreset) {
        guard let view = pdfView else { return }
        switch preset {
        case .fitWidth:
            view.autoScales = true
        case .fitPage:
            guard let page = view.currentPage else { return }
            let bounds = page.bounds(for: view.displayBox)
            let scale = min((view.bounds.width - 36) / bounds.width, (view.bounds.height - 36) / bounds.height)
            view.autoScales = false
            view.scaleFactor = max(scale, view.minScaleFactor)
        case .percent(let factor):
            view.autoScales = false
            view.scaleFactor = view.scaleFactorForSizeToFit * factor
        }
        syncZoom()
    }

    private lazy var verifiedExaminerQuestions: [TopicalQuestion] = {
        let file = paths.dir.appendingPathComponent("topics.json")
        guard let data = try? Data(contentsOf: file),
              let index = try? JSONDecoder().decode(PaperTopicIndex.self, from: data),
              index.fingerprint == TopicQuestionIndex.fingerprint(paths.pdf) else { return [] }
        return index.questions.filter { $0.examinerEvidence != nil }
    }()

    func examinerQuestions(on pageID: UUID) -> [(String, Double)] {
        guard let page = meta.pages.firstIndex(where: { $0.id == pageID }) else { return [] }
        return verifiedExaminerQuestions.compactMap { question in
            guard let portion = question.portions.first(where: { $0.page == page }) else { return nil }
            return (question.label, portion.top)
        }
    }

    // MARK: PDFPageOverlayViewProvider

    func pdfView(_ pdfView: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        let index = document.index(for: page)
        guard index != NSNotFound, index < meta.pages.count else { return nil }
        let id = meta.pages[index].id
        if let existing = overlays[id] { return existing }

        let overlay = PageOverlayView(pageID: id, pageSize: page.bounds(for: .cropBox).size, session: self)
        overlay.addInteraction(makePencilInteraction())
        overlay.ink.setRenderScale(renderScale)
        overlay.ink.setStrokes(ink(for: id))
        overlay.reloadObjects(objects(on: id))
        overlay.apply(tools: tools)
        overlay.setSelected(selectedObjectID)
        overlay.setVaulted(vaultedPages.contains(id), opens: meta.speedrun?.opens(id))
        if let rects = searchHighlights[id] {
            overlay.setSearchHighlights(rects, current: currentHighlight?.pageID == id ? currentHighlight?.rect : nil)
        }
        overlays[id] = overlay
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
        (overlayView as? PageOverlayView)?.apply(tools: tools)
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        // Ink lives in the session, so off-screen canvases can be dropped to keep memory flat.
        guard let overlay = overlayView as? PageOverlayView, overlays.count > 8 else { return }
        overlays[overlay.pageID] = nil
        refreshInkSelection()
    }

    private func applyTools() {
        for overlay in overlays.values {
            overlay.apply(tools: tools)
        }
        if let view = pdfView as? NotePDFView {
            view.twoFingerScroll = tools.fingerDrawing
            view.allowsPencilScroll = tools.tool == .hand
        }
        if tools.tool != .hand && tools.tool != .text && selectedObjectID != nil,
           !(tools.tool == .lasso && selectedObject?.hasImage == true) {
            selectObject(nil)
        }
    }

    // MARK: Apple Pencil (double-tap & Pencil Pro squeeze)

    /// The note listens for double-taps and squeezes on the window, the page stack and every
    /// page, so they arrive wherever the Pencil is hovering (over a page, a toolbar or a menu).
    func makePencilInteraction() -> UIPencilInteraction {
        let interaction = UIPencilInteraction()
        interaction.delegate = self
        return interaction
    }

    /// When each kind of double-tap / squeeze event last arrived.
    private var lastPencilEvent: [String: CFTimeInterval] = [:]
    private var squeezeRouter = PencilSqueezeRouter()

    /// One double-tap or squeeze can reach more than one of those listeners at the same instant:
    /// act on it once. (Two real ones are never this close together.)
    private func isEcho(_ event: String) -> Bool {
        let now = CACurrentMediaTime()
        defer { lastPencilEvent[event] = now }
        if let last = lastPencilEvent[event], now - last < 0.1 { return true }
        return false
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        // On iPadOS 17.5+ the newer callback below is used instead.
        if #available(iOS 17.5, *) { return }
        guard !isEcho("tap") else { return }
        tools.handleDoubleTap()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        guard !isEcho("tap") else { return }
        tools.handleDoubleTap()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        let phase: PencilSqueezePhase
        switch squeeze.phase {
        case .began: phase = .began
        case .ended: phase = .ended
        case .cancelled: phase = .cancelled
        default: return
        }
        guard !isEcho("squeeze \(phase)") else { return }
        let canvases = selectedCanvases
        let primary = canvases.first { $0.pageID == inkSelection?.pageID } ?? canvases.first
        switch squeezeRouter.handle(phase, hasSelection: primary != nil) {
        case .duplicateSelection:
            guard let previousCanvas = primary else { return }
            previousCanvas.finishHoverMove()
            let selected = selectedCanvases
            guard let canvas = selected.first(where: { $0.pageID == inkSelection?.pageID }) ?? selected.first else { return }
            duplicateInkSelection()
            let point = squeeze.hoverPose.flatMap { pose in
                interaction.view.map { canvas.convert(pose.location, from: $0) }
            }
            hoverMoveCanvas = canvas
            canvas.startHoverMove(at: point)
        case .eraser(let eraserPhase):
            tools.handleSqueeze(eraserPhase)
        case .none:
            break
        }
    }

    // MARK: Ink

    func ink(for pageID: UUID) -> [InkStroke] {
        if let existing = strokes[pageID] { return existing }
        let loaded = InkStorage.load(pageID: pageID, paths: paths)
        strokes[pageID] = loaded
        return loaded
    }

    func inkCanvasShouldBeginInput(_ canvas: InkCanvasView) -> Bool {
        // A Pencil touch on a page that's still gliding just stops it.
        !((pdfView as? NotePDFView)?.haltScrolling() ?? false)
    }

    func inkCanvas(_ canvas: InkCanvasView, didCommit strokes: [InkStroke], replacing previous: [InkStroke], actionName: String) {
        applyInk(pageID: canvas.pageID, strokes, previous: previous, actionName: actionName, fromCanvas: true)
        if actionName == "Ink" || actionName == "Shape", strokes.count > previous.count {
            appendPageIfWritingOnLastPage(canvas.pageID)
        }
    }

    func inkCanvasDidBeginInput(_ canvas: InkCanvasView, grabbingSelection: Bool) -> Bool {
        inputActive = true
        EnergyPolicy.shared.setWriting(true)
        activeCanvas = canvas
        noteWriting(on: canvas.pageID)
        // Only one selection at a time: touching a page lets go of anything selected elsewhere
        // (unless the touch grabs the selection, which can reach over several pages).
        var dismissed = false
        if !grabbingSelection {
            for overlay in overlays.values where overlay.ink !== canvas && overlay.ink.selectionCount > 0 {
                overlay.ink.clearSelection()
                dismissed = true
            }
        }
        if selectedObjectID != nil {
            selectObject(nil)
            dismissed = true
        }
        if showPaperPicker && tools.tool.isInk { showPaperPicker = false }
        return dismissed
    }

    func inkCanvasSelectionDidChange(_ canvas: InkCanvasView) {
        refreshInkSelection(preferring: canvas)
    }

    /// Every page with part of the ink selection (a lasso can reach over the page border).
    private var selectedCanvases: [InkCanvasView] {
        overlays.values.map { $0.ink }.filter { $0.selectionCount > 0 }
    }

    private func refreshInkSelection(preferring canvas: InkCanvasView? = nil) {
        let selected = selectedCanvases
        guard !selected.isEmpty else {
            if inkSelection != nil { inkSelection = nil }
            return
        }
        let primary = selected.first { $0 === canvas } ?? selected.first { $0.pageID == inkSelection?.pageID } ?? selected[0]
        let info = InkSelectionInfo(pageID: primary.pageID, count: selected.reduce(0) { $0 + $1.selectionCount })
        if inkSelection != info { inkSelection = info }
    }

    // MARK: Strokes written across the page border

    /// Whole strokes written across pages were erased on one page: their pieces on the other
    /// pages go too, in the same Undo.
    func inkCanvas(_ canvas: InkCanvasView, didEraseLinked links: Set<UUID>) {
        for overlay in overlays.values where overlay.ink !== canvas {
            guard overlay.ink.eraseLinked(links) else { continue }
            if overlay.ink !== activeCanvas, !externallyErasing.contains(where: { $0 === overlay.ink }) {
                externallyErasing.append(overlay.ink)
            }
        }
        // Neighbouring pages that aren't on screen.
        guard let index = meta.pages.firstIndex(where: { $0.id == canvas.pageID }) else { return }
        for page in meta.pages[max(0, index - 2)...min(meta.pages.count - 1, index + 2)] where overlays[page.id] == nil {
            let current = ink(for: page.id)
            let kept = current.filter { stroke in stroke.link.map { !links.contains($0) } ?? true }
            if kept.count != current.count {
                applyInk(pageID: page.id, kept, previous: current, actionName: "Erase", fromCanvas: false)
            }
        }
    }

    /// A lasso closed on one page: the pages it reaches over select what it catches, then every
    /// page selects the rest of any stroke written across pages that's in the selection.
    func inkCanvas(_ canvas: InkCanvasView, didCloseLassoAt windowPoints: [CGPoint]) {
        let canvases = overlays.values.map { $0.ink }
        for other in canvases where other !== canvas && other.window != nil {
            other.selectCaught(byWindowPolygon: windowPoints)
        }
        let links = canvases.reduce(into: Set<UUID>()) { $0.formUnion($1.selectedLinks) }
        if !links.isEmpty {
            for page in canvases { page.selectLinked(links) }
        }
        refreshInkSelection(preferring: canvas)
        guard inkSelection == nil, !canvas.isLocked else { return }
        let loop = CGMutablePath()
        loop.addLines(between: windowPoints.map { canvas.convert($0, from: nil) })
        loop.closeSubpath()
        let image = objects(on: canvas.pageID).last {
            $0.hasImage && loop.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        if let image = image { selectObject(image.id) }
    }

    /// Strokes moved onto another page while a selection on several pages is being put down
    /// wait until every page has finished (see `putDownArrivals`).
    private var droppingSelection = false
    private var arrivals: [UUID: [InkStroke]] = [:]

    func inkCanvas(_ canvas: InkCanvasView, movingSelection phase: SelectionMovePhase, by offset: CGVector, at windowPoint: CGPoint) {
        let others = overlays.values.map { $0.ink }.filter { $0 !== canvas }
        switch phase {
        case .began, .moved:
            others.forEach { $0.followSelectionMove(phase, by: offset) }
            dragging(atWindowPoint: windowPoint) { [weak canvas] point in canvas?.continueSelectionMove(atWindowPoint: point) }
        case .ending:
            dragging(atWindowPoint: nil, follow: nil)
            droppingSelection = true
            others.forEach { $0.followSelectionMove(.ending, by: offset) }
        case .ended:
            droppingSelection = false
            putDownArrivals()
        case .cancelled:
            dragging(atWindowPoint: nil, follow: nil)
            others.forEach { $0.followSelectionMove(.cancelled, by: offset) }
            droppingSelection = false
            arrivals = [:]
        }
    }

    private func putDownArrivals() {
        let pending = arrivals
        arrivals = [:]
        for (pageID, arrived) in pending {
            let previous = ink(for: pageID)
            applyInk(pageID: pageID, previous + arrived, previous: previous, actionName: "Move to Page", fromCanvas: false)
            overlays[pageID]?.ink.select(Set(arrived.map { $0.id }))
        }
    }

    // MARK: Scrolling while dragging near the top or bottom

    private var autoscrollLink: CADisplayLink?
    private var autoscrollPoint: CGPoint?
    private var autoscrollFollow: ((CGPoint) -> Void)?

    /// Something is being dragged at this window point (nil: let go). Near the top or bottom of
    /// the pages they scroll, so it can be taken onto a page that isn't on screen yet; `follow`
    /// keeps the dragged thing under the finger while the pages move.
    func dragging(atWindowPoint point: CGPoint?, follow: ((CGPoint) -> Void)?) {
        autoscrollPoint = point
        autoscrollFollow = follow
        guard let point = point, autoscrollSpeed(at: point) != 0 else {
            stopAutoscroll()
            return
        }
        guard autoscrollLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(autoscrollTick))
        let rate: Float = EnergyPolicy.shared.snapshot.reduceEffects ? 30 : 60
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        autoscrollLink = link
    }

    private func stopAutoscroll() {
        autoscrollLink?.invalidate()
        autoscrollLink = nil
    }

    /// -1…1: how deep into the strip along the top (negative) or bottom of the pages the point is.
    private func autoscrollSpeed(at point: CGPoint) -> CGFloat {
        guard let view = pdfView, view.window != nil else { return 0 }
        let frame = view.convert(view.bounds, to: nil)
        let strip: CGFloat = 90
        if point.y < frame.minY + strip { return -min(1, (frame.minY + strip - point.y) / strip) }
        if point.y > frame.maxY - strip { return min(1, (point.y - (frame.maxY - strip)) / strip) }
        return 0
    }

    @objc private func autoscrollTick() {
        guard let point = autoscrollPoint, let view = pdfView as? NotePDFView else {
            stopAutoscroll()
            return
        }
        let speed = autoscrollSpeed(at: point)
        guard speed != 0 else {
            stopAutoscroll()
            return
        }
        // Faster the closer to the edge, up to about 900 points a second.
        if view.scrollPages(by: speed * abs(speed) * 15) != 0 {
            autoscrollFollow?(point)
        }
    }

    func inkCanvas(_ canvas: InkCanvasView, didRequestTextAt point: CGPoint) {
        addTextBox(pageID: canvas.pageID, at: point)
    }

    func inkCanvas(_ canvas: InkCanvasView, didTapSelectAt point: CGPoint, allowPaste: Bool) {
        guard tools.tool == .lasso, let overlay = overlays[canvas.pageID], !overlay.isVaulted else { return }
        let hadSelection = inkSelection != nil || selectedObjectID != nil
        clearInkSelection()
        selectObject(nil)
        guard !canvas.selectShape(at: point) else { return }
        if let id = overlay.imageID(at: point) {
            selectObject(id)
        } else if allowPaste && !hadSelection {
            overlay.offerImagePaste(at: point)
        }
    }

    /// The eraser crossed the page edge: keep erasing on the page underneath.
    func inkCanvas(_ canvas: InkCanvasView, eraseAtWindowPoint point: CGPoint) {
        for overlay in overlays.values where overlay.ink !== canvas && overlay.ink.window != nil {
            let local = overlay.ink.convert(point, from: nil)
            guard overlay.ink.bounds.contains(local) else { continue }
            if !externallyErasing.contains(where: { $0 === overlay.ink }) {
                externallyErasing.append(overlay.ink)
            }
            overlay.ink.eraseFromNeighbour(at: local)
            return
        }
    }

    func inkCanvasDidFinishErasing(_ canvas: InkCanvasView) {
        let neighbours = externallyErasing
        externallyErasing.removeAll()
        for other in neighbours {
            other.finishNeighbourErase()
        }
    }

    /// The pen crossed the page edge: the page underneath keeps drawing the same stroke.
    func inkCanvas(_ canvas: InkCanvasView, carryInkTo point: CGPoint, pressure: Float, template: InkStroke) {
        let target = neighbourCanvas(at: point, excluding: canvas)
        if let current = carryTarget, current !== target {
            current.endCarriedPiece(atWindowPoint: point)
            carryTarget = nil
        }
        guard let target = target else { return }
        if !carriedCanvases.contains(where: { $0 === target }) {
            carriedCanvases.append(target)
        }
        carryTarget = target
        target.carryInk(atWindowPoint: point, pressure: pressure, template: template)
    }

    func inkCanvas(_ canvas: InkCanvasView, didReturnInkAt point: CGPoint) {
        carryTarget?.endCarriedPiece(atWindowPoint: point)
        carryTarget = nil
    }

    func inkCanvasDidEndInput(_ canvas: InkCanvasView, cancelled: Bool) {
        inputActive = false
        EnergyPolicy.shared.setWriting(false)
        let carried = carriedCanvases
        carriedCanvases.removeAll()
        carryTarget = nil
        // Same touch event as the page the stroke started on, so it's all one undo step.
        for other in carried where other !== canvas {
            if cancelled {
                other.cancelCarriedInk()
            } else {
                other.finishCarriedInk()
            }
        }
    }

    // MARK: Moving things onto another page

    /// One floating copy per page being dragged from (and one for a text box or picture).
    private var dragGhosts: [ObjectIdentifier: UIView] = [:]

    /// Shows `view` floating above every page at a window frame. A nil view moves the current
    /// one; a nil frame removes it. `owner`: the page canvas it's from (nil: a text box or picture).
    func setDragGhost(_ view: UIView?, windowFrame: CGRect?, owner: AnyObject? = nil) {
        let key = owner.map { ObjectIdentifier($0) } ?? ObjectIdentifier(NoteSession.self)
        guard let pdfView = pdfView, let windowFrame = windowFrame else {
            dragGhosts.removeValue(forKey: key)?.removeFromSuperview()
            return
        }
        if let view = view {
            dragGhosts[key]?.removeFromSuperview()
            view.isUserInteractionEnabled = false
            view.layer.shadowColor = UIColor.black.cgColor
            view.layer.shadowOpacity = 0.18
            view.layer.shadowRadius = 8
            view.layer.shadowOffset = CGSize(width: 0, height: 3)
            pdfView.addSubview(view)
            dragGhosts[key] = view
        }
        dragGhosts[key]?.frame = pdfView.convert(windowFrame, from: nil)
    }

    func inkCanvas(_ canvas: InkCanvasView, dragGhost image: UIImage?, windowFrame: CGRect?) {
        setDragGhost(image.map { UIImageView(image: $0) }, windowFrame: windowFrame, owner: canvas)
    }

    func inkCanvas(_ canvas: InkCanvasView, handOver moved: [InkStroke], droppedAt windowPoint: CGPoint) -> Bool {
        guard let target = neighbourCanvas(at: windowPoint, excluding: canvas) else { return false }
        let map = pageMapping(from: canvas, to: target)
        let arrived = moved.map { $0.transformed(by: map) }
        if droppingSelection {
            arrivals[target.pageID, default: []] += arrived
            return true
        }
        let previous = ink(for: target.pageID)
        let updated = previous + arrived
        // Same touch as the source page's commit, so one Undo brings both pages back.
        applyInk(pageID: target.pageID, updated, previous: previous, actionName: "Move to Page", fromCanvas: false)
        target.select(Set(arrived.map { $0.id }))
        return true
    }

    /// A text box or picture let go over another page: it moves to that page.
    func moveObject(_ object: PageObject, droppedAt windowPoint: CGPoint) -> Bool {
        guard let source = overlays[object.pageID]?.ink,
              let target = neighbourCanvas(at: windowPoint, excluding: source),
              let index = meta.objects.firstIndex(where: { $0.id == object.id }) else { return false }
        var moved = object
        moved.pageID = target.pageID
        moved.frame = object.frame.applying(pageMapping(from: source, to: target))
        meta.objects[index] = moved
        overlays[object.pageID]?.reloadObjects(objects(on: object.pageID))
        overlays[target.pageID]?.reloadObjects(objects(on: target.pageID))
        thumbs.pageChanged(object.pageID)
        thumbs.pageChanged(target.pageID)
        metaDirty = true
        if search.isActive { updateSearchResults(resetPosition: false) }
        scheduleSave()
        return true
    }

    /// Converts page points on one page to page points on another (pages scroll together).
    private func pageMapping(from source: UIView, to target: UIView) -> CGAffineTransform {
        let origin = target.convert(source.convert(CGPoint.zero, to: nil), from: nil)
        let unit = target.convert(source.convert(CGPoint(x: 100, y: 0), to: nil), from: nil)
        let scale = hypot(unit.x - origin.x, unit.y - origin.y) / 100
        return CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
    }

    private func neighbourCanvas(at windowPoint: CGPoint, excluding source: InkCanvasView) -> InkCanvasView? {
        for overlay in overlays.values where overlay.ink !== source && overlay.ink.window != nil && !overlay.ink.isLocked {
            let local = overlay.ink.convert(windowPoint, from: nil)
            if overlay.ink.bounds.insetBy(dx: -1, dy: -1).contains(local) { return overlay.ink }
        }
        return nil
    }

    /// Stores a page's new ink and registers undo (redo is registered automatically during undo).
    private func applyInk(pageID: UUID, _ new: [InkStroke], previous: [InkStroke], actionName: String, fromCanvas: Bool) {
        if fromCanvas, actionName == "Ink" || actionName == "Shape", new.count > previous.count {
            strokeMeter.record(new.count - previous.count)
        }
        strokes[pageID] = new
        if !fromCanvas {
            overlays[pageID]?.ink.setStrokes(new)
        }
        recordHistory(pageID: pageID, previous: previous, new: new,
                      fromInput: fromCanvas && (actionName == "Ink" || actionName == "Shape"))
        changedSinceVersion = true
        history.registerUndo(withTarget: self) { session in
            session.applyInk(pageID: pageID, previous, previous: new, actionName: actionName, fromCanvas: false)
        }
        history.setActionName(actionName)
        dirtyInk.insert(pageID)
        pendingThumbs.insert(pageID)
        searchDirty.insert(pageID)
        noteWriting(on: pageID)
        scheduleSave()
        scheduleThumbRefresh()
        scheduleIndexing()
        DispatchQueue.main.async { [weak self] in self?.refreshUndoState() }
    }

    /// Appends what changed to the page's history log (for the replay).
    private func recordHistory(pageID: UUID, previous: [InkStroke], new: [InkStroke], fromInput: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        let useStrokeTime = fromInput && !history.isUndoing && !history.isRedoing
        var events = PageHistoryLog.diff(from: previous, to: new, time: now, useStrokeTime: useStrokeTime)
        guard !events.isEmpty else { return }

        if !historyStarted.contains(pageID) {
            historyStarted.insert(pageID)
            if !previous.isEmpty && !PageHistoryLog.exists(for: pageID, paths: paths) {
                // Ink from before history existed becomes the replay's starting point.
                let earliest = previous.map { $0.time }.filter { $0 > 0 }.min() ?? (now - 1)
                events.insert(.snapshot(time: min(earliest, now - 1), strokes: previous), at: 0)
            }
        }
        let paths = self.paths
        saveQueue.async { PageHistoryLog.append(events, pageID: pageID, paths: paths) }
    }

    /// Everything that happened on a page, oldest first (for the replay).
    func historyEvents(for pageID: UUID) -> [HistoryEvent] {
        saveQueue.sync {}
        let logged = PageHistoryLog.load(pageID: pageID, paths: paths)
        if !logged.isEmpty { return logged }
        // No log yet: rebuild an approximate timeline from stroke timestamps.
        let current = ink(for: pageID)
        let undated = current.filter { $0.time == 0 }
        var events: [HistoryEvent] = []
        if !undated.isEmpty {
            let first = current.map { $0.time }.filter { $0 > 0 }.min() ?? Date().timeIntervalSinceReferenceDate
            events.append(.snapshot(time: first - 1, strokes: undated))
        }
        for stroke in current.filter({ $0.time > 0 }).sorted(by: { $0.time < $1.time }) {
            events.append(.add(time: stroke.time, strokes: [stroke]))
        }
        return events
    }

    func replay(pageIndex: Int) {
        guard pageIndex >= 0, pageIndex < meta.pages.count else { return }
        replayTarget = ReplayTarget(id: meta.pages[pageIndex].id)
    }

    /// Replays every page you wrote on, from the first one you wrote on.
    func replayWholeNote() {
        guard let first = writingOrder().first else {
            replay(pageIndex: chrome.currentPageIndex)
            return
        }
        replayTarget = ReplayTarget(id: meta.pages[first].id, wholeNote: true)
    }

    /// The pages you've written on (their indexes), in the order you first wrote on them.
    func writingOrder() -> [Int] {
        meta.pages.indices
            .compactMap { index -> (index: Int, start: Double)? in
                historyEvents(for: meta.pages[index].id).map { $0.time }.min().map { (index, $0) }
            }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.index < $1.index }
            .map { $0.index }
    }

    /// When every stroke in the note was written (seconds since 2001), for the strokes log.
    func strokeTimes() async -> [Double] {
        var times: [Double] = []
        var missing: [UUID] = []
        for page in meta.pages {
            if let loaded = strokes[page.id] {
                times += loaded.map { $0.time }
            } else {
                missing.append(page.id)
            }
        }
        let paths = self.paths
        let others = await Task.detached(priority: .userInitiated) { () -> [Double] in
            missing.flatMap { InkStorage.load(pageID: $0, paths: paths).map { $0.time } }
        }.value
        return times + others
    }

    func deleteInkSelection() {
        selectedCanvases.forEach { $0.deleteSelection() }
    }

    func duplicateInkSelection() {
        var links: [UUID: UUID] = [:]
        for canvas in selectedCanvases { canvas.duplicateSelection(linkMap: &links) }
    }

    func recolorInkSelection(hex: String) {
        let color = InkColor.rgb(hex: hex)
        selectedCanvases.forEach { $0.recolorSelection(color) }
    }

    func clearInkSelection() {
        selectedCanvases.forEach { $0.clearSelection() }
        inkSelection = nil
    }

    // MARK: Handwriting → text / math

    func convertInkSelection(_ mode: ConversionMode) {
        guard let info = inkSelection,
              let snapshot = overlays[info.pageID]?.ink.selectionSnapshot() else { return }
        isBusy = true
        busyMessage = mode == .math ? "Reading maths…" : "Reading handwriting…"
        let image = HandwritingRecognizer.render(strokes: snapshot.strokes, bounds: snapshot.bounds)

        // Maths: the on-device LaTeX model (falls back to plain text recognition if unavailable).
        if mode == .math, let cgImage = image, MathRecognizer.shared.isAvailable {
            MathRecognizer.shared.recognize(cgImage) { [weak self] result in
                guard let self = self else { return }
                self.isBusy = false
                var request = ConversionRequest(
                    pageID: info.pageID,
                    mode: .math,
                    bounds: snapshot.bounds,
                    strokeIDs: Set(snapshot.strokes.map { $0.id }),
                    color: snapshot.strokes.first?.color ?? 0,
                    recognized: (try? result.get()) ?? ""
                )
                request.isLatex = true
                self.conversion = request
            }
            return
        }

        HandwritingRecognizer.recognize(image: image, math: mode == .math) { [weak self] text in
            guard let self = self else { return }
            self.isBusy = false
            self.conversion = ConversionRequest(
                pageID: info.pageID,
                mode: mode,
                bounds: snapshot.bounds,
                strokeIDs: Set(snapshot.strokes.map { $0.id }),
                color: snapshot.strokes.first?.color ?? 0,
                recognized: text ?? ""
            )
        }
    }

    /// Puts the typed text on the page, optionally removing the handwriting it came from.
    func finishConversion(_ request: ConversionRequest, text: String, replaceInk: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lines = max(1, trimmed.components(separatedBy: "\n").count)
        let fontSize = min(56, max(12, request.bounds.height / CGFloat(lines) * 0.62))
        addTextObject(
            pageID: request.pageID,
            text: trimmed,
            near: request.bounds,
            placeRight: false,
            fontSize: fontSize,
            colorHex: InkColor.hex(request.color)
        )
        if replaceInk {
            let current = ink(for: request.pageID)
            let remaining = current.filter { !request.strokeIDs.contains($0.id) }
            if remaining.count != current.count {
                applyInk(pageID: request.pageID, remaining, previous: current, actionName: "Convert", fromCanvas: false)
            }
        }
        clearInkSelection()
    }

    /// Typed maths (a KaTeX rendering) placed over / next to the handwriting.
    func insertTypedMath(_ request: ConversionRequest, latex: String, image: UIImage, renderedSize: CGSize,
                         replaceInk: Bool, placeRight: Bool) {
        guard let size = pageSize(of: request.pageID), let data = image.pngData() else { return }
        let bounds = request.bounds
        let aspect = renderedSize.width / max(renderedSize.height, 1)
        var height = min(max(placeRight ? bounds.height * 0.8 : bounds.height, 24), 220)
        var width = height * aspect
        let maxWidth = size.width - 16
        if width > maxWidth {
            width = maxWidth
            height = width / max(aspect, 0.01)
        }
        var origin = placeRight
            ? CGPoint(x: bounds.maxX + 10, y: bounds.midY - height / 2)
            : CGPoint(x: bounds.minX, y: bounds.midY - height / 2)
        if placeRight && origin.x + width > size.width - 8 {
            origin = CGPoint(x: bounds.minX, y: bounds.maxY + 6)
        }
        origin.x = min(max(8, origin.x), size.width - width - 8)
        origin.y = min(max(8, origin.y), size.height - height - 8)

        let object = PageObject(
            id: UUID(),
            pageID: request.pageID,
            kind: .math,
            frame: CGRect(origin: origin, size: CGSize(width: width, height: height)),
            text: latex,
            fontSize: 0,
            colorHex: InkColor.hex(request.color)
        )
        paths.ensureDirectories()
        guard (try? data.write(to: paths.image(object.id))) != nil else { return }
        meta.objects.append(object)
        metaDirty = true
        overlays[request.pageID]?.reloadObjects(objects(on: request.pageID))
        thumbs.pageChanged(request.pageID)

        if replaceInk {
            let current = ink(for: request.pageID)
            let remaining = current.filter { !request.strokeIDs.contains($0.id) }
            if remaining.count != current.count {
                applyInk(pageID: request.pageID, remaining, previous: current, actionName: "Convert", fromCanvas: false)
            }
        }
        clearInkSelection()
        scheduleSave()
    }

    // MARK: ChatGPT (no API key – your normal ChatGPT, in a side pane or the app)

    /// A picture of part of a page (or the whole page) exactly as it looks.
    func renderImage(pageID: UUID, crop: CGRect?) -> UIImage? {
        guard let inputs = thumbnailInputs(pageID: pageID) else { return nil }
        let pageRect = CGRect(origin: .zero, size: inputs.pageSize)
        let area = (crop ?? pageRect).insetBy(dx: crop == nil ? 0 : -24, dy: crop == nil ? 0 : -24).intersection(pageRect)
        guard !area.isNull, area.width > 1, area.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: area.size, format: format).image { ctx in
            ctx.cgContext.translateBy(x: -area.minX, y: -area.minY)
            NoteExporter.drawPage(page: inputs.page, rect: pageRect, strokes: inputs.strokes,
                                  objects: inputs.objects, paths: paths, in: ctx.cgContext)
        }
    }

    /// "Ask ChatGPT" on the lasso selection (or the current page when nothing is selected).
    func askChatGPT() {
        var images: [UIImage] = []
        var title = "This page"
        if let info = inkSelection, let selection = overlays[info.pageID]?.ink.selectionSnapshot(),
           let image = renderImage(pageID: info.pageID, crop: selection.bounds) {
            images = [image]
            title = "Your selection"
        } else if chrome.currentPageIndex < meta.pages.count,
                  let image = renderImage(pageID: meta.pages[chrome.currentPageIndex].id, crop: nil) {
            images = [image]
            title = "Page \(chrome.currentPageIndex + 1)"
        }
        guard !images.isEmpty else { return }
        openChatGPT(ChatGPTRequest(images: images, prompt: "", title: title))
    }

    func askChatGPTAboutDocument() {
        guard meta.pages.count <= 30 else {
            store.errorMessage = "This note has more than 30 pages. Ask about individual pages instead."
            return
        }
        let images = meta.pages.compactMap { page in
            renderImage(pageID: page.id, crop: nil).map { Self.downscaled($0, maxDimension: 1400) }
        }
        guard images.count == meta.pages.count else {
            store.errorMessage = "Couldn’t render every page of this note."
            return
        }
        openChatGPT(ChatGPTRequest(images: images, prompt: "", title: "Entire note · \(images.count) pages"))
    }

    /// When the timer ends: send the pages you worked on during it for marking.
    func markWithChatGPT() {
        let since = timer.startedAt ?? Date().addingTimeInterval(-3600)
        var worked = activity.pagesWorked(since: since)
        if worked.isEmpty, chrome.currentPageIndex < meta.pages.count {
            worked = [meta.pages[chrome.currentPageIndex].id]
        }
        let pages = meta.pages.map { $0.id }.filter { worked.contains($0) }
        let images = pages.prefix(6).compactMap { renderImage(pageID: $0, crop: nil) }
        guard !images.isEmpty else { return }
        let prompt = "Please mark my work like a teacher: check every answer, explain any mistakes, show the correct working and give me a score."
        openChatGPT(ChatGPTRequest(images: images, prompt: prompt,
                                   title: images.count == 1 ? "1 page from this session" : "\(images.count) pages from this session"))
    }

    private func openChatGPT(_ request: ChatGPTRequest) {
        chatGPTRequest = request
        closeVersions()
        showChatGPT = true

    }

    /// Math: writes the answer next to the handwriting (keeps the ink).
    func insertConversionAnswer(_ request: ConversionRequest, answer: String) {
        let fontSize = min(56, max(14, request.bounds.height * 0.6))
        addTextObject(
            pageID: request.pageID,
            text: answer,
            near: request.bounds,
            placeRight: true,
            fontSize: fontSize,
            colorHex: InkColor.hex(request.color)
        )
        clearInkSelection()
    }

    // MARK: Search (handwriting, typed text and PDF text)

    private func scheduleIndexing() {
        indexWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.indexDirtyPages(urgent: false) }
        indexWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// Sends pages whose ink changed to the background reader.
    private func indexDirtyPages(urgent: Bool) {
        indexWork?.cancel()
        indexWork = nil
        guard !searchDirty.isEmpty else { return }
        // Keep only page IDs while maintenance is deferred. The ink is already autosaved;
        // retaining a full snapshot of every edited page through Low Power Mode wastes memory.
        guard EnergyPolicy.shared.snapshot.allowsRecognition(urgent: urgent) else { return }
        let stamp = Date().timeIntervalSinceReferenceDate
        var jobs: [SearchIndexer.PageJob] = []
        for (number, info) in meta.pages.enumerated() where searchDirty.contains(info.id) {
            guard let page = document.page(at: number) else { continue }
            jobs.append(SearchIndexer.PageJob(
                pageID: info.id,
                pageSize: page.bounds(for: .cropBox).size,
                strokes: ink(for: info.id),
                pdfIndex: nil,
                stamp: stamp, photoIDs: objects(on: info.id).filter { $0.kind == .image }.map(\.id)
            ))
        }
        searchDirty.removeAll()
        SearchIndexer.shared.submit(noteID: meta.id, paths: paths, jobs: jobs, urgent: urgent)
        search.isReading = SearchIndexer.shared.isBusy(noteID: meta.id)
    }

    private func searchActivationChanged(_ active: Bool) {
        if active {
            SearchIndexer.shared.indexFromDisk(meta: meta, paths: paths, urgent: true)
            indexDirtyPages(urgent: true)
            search.isReading = SearchIndexer.shared.isBusy(noteID: meta.id)
        }
        updateSearchResults(resetPosition: true)
    }

    private func searchIndexChanged() {
        let busy = SearchIndexer.shared.isBusy(noteID: meta.id)
        if search.isReading != busy { search.isReading = busy }
        if search.isActive { updateSearchResults(resetPosition: false) }
        jumpToFirstIfPending()
    }

    /// Finds every match in the note and highlights them on the pages.
    func updateSearchResults(resetPosition: Bool) {
        let query = SearchQuery(search.query)
        guard search.isActive, !query.isEmpty else {
            if !search.matches.isEmpty { search.matches = [] }
            search.current = nil
            applySearchHighlights()
            return
        }

        var found: [(pageIndex: Int, pageID: UUID, rect: CGRect, snippet: String, source: SearchSource)] = []
        let index = SearchIndexer.shared.index(noteID: meta.id, paths: paths)
        for (number, info) in meta.pages.enumerated() {
            if let page = index.page(info.id) {
                for line in page.lines + (page.pdfLines ?? []) {
                    let text = line.map { $0.t }.joined(separator: " ")
                    for word in line where query.matches(word: SearchQuery.normalize(word.t)) {
                        found.append((number, info.id, word.rect, text, .handwriting))
                    }
                }
            }
            for object in meta.objects where object.pageID == info.id && object.kind == .image {
                for line in index.photoLines(object) {
                    let text = line.map(\.t).joined(separator: " ")
                    for word in line where query.matches(word: SearchQuery.normalize(word.t)) {
                        found.append((number, info.id, word.rect, text, .photo))
                    }
                }
            }
            for object in meta.objects where object.pageID == info.id && object.kind == .text {
                let lines = object.text.components(separatedBy: .newlines)
                if let hit = lines.first(where: { line in SearchQuery.words(in: line).contains { query.matches(word: $0) } }) {
                    found.append((number, info.id, object.frame, hit.trimmingCharacters(in: .whitespaces), .typed))
                }
            }
        }

        // Text inside imported PDFs, straight from PDFKit (exact positions).
        if meta.pages.contains(where: { $0.kind == .imported }) {
            for selection in document.findString(query.text, withOptions: [.caseInsensitive, .diacriticInsensitive]) {
                for page in selection.pages {
                    let number = document.index(for: page)
                    guard number != NSNotFound, number < meta.pages.count else { continue }
                    let crop = page.bounds(for: .cropBox)
                    let box = selection.bounds(for: page)
                    let rect = CGRect(x: box.minX - crop.minX, y: crop.maxY - box.maxY, width: box.width, height: box.height)
                    let line = (selection.copy() as? PDFSelection) ?? selection
                    line.extendForLineBoundaries()
                    let snippet = (line.string ?? selection.string ?? query.text)
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    found.append((number, meta.pages[number].id, rect, snippet, .pdf))
                }
            }
        }

        found.sort {
            if $0.pageIndex != $1.pageIndex { return $0.pageIndex < $1.pageIndex }
            if abs($0.rect.midY - $1.rect.midY) > 6 { return $0.rect.midY < $1.rect.midY }
            return $0.rect.minX < $1.rect.minX
        }
        let matches = found.enumerated().map { position, item in
            NoteSearch.Match(id: position, pageIndex: item.pageIndex, pageID: item.pageID,
                             rect: item.rect, snippet: item.snippet, source: item.source)
        }
        search.matches = matches
        if resetPosition || matches.isEmpty {
            search.current = nil
        } else if let current = search.current {
            search.current = min(current, matches.count - 1)
        }
        applySearchHighlights()
    }

    private func applySearchHighlights() {
        var byPage: [UUID: [CGRect]] = [:]
        for match in search.matches {
            byPage[match.pageID, default: []].append(match.rect)
        }
        let current = search.current.flatMap { search.matches.indices.contains($0) ? search.matches[$0] : nil }
        searchHighlights = byPage
        currentHighlight = current.map { (pageID: $0.pageID, rect: $0.rect) }
        for (id, overlay) in overlays {
            overlay.setSearchHighlights(byPage[id] ?? [], current: current?.pageID == id ? current?.rect : nil)
        }
    }

    /// Scrolls to a match and marks it as the current one.
    func goToSearchMatch(_ position: Int) {
        let count = search.matches.count
        guard count > 0 else { return }
        let index = ((position % count) + count) % count
        search.current = index
        applySearchHighlights()
        let match = search.matches[index]
        guard let page = document.page(at: match.pageIndex), let view = pdfView else { return }
        let crop = page.bounds(for: .cropBox)
        let target = CGRect(x: crop.minX + match.rect.minX, y: crop.maxY - match.rect.maxY,
                            width: match.rect.width, height: match.rect.height)
            .insetBy(dx: -40, dy: -140)
        view.go(to: target, on: page)
        chrome.currentPageIndex = match.pageIndex
    }

    func nextSearchMatch() {
        goToSearchMatch(search.current.map { $0 + 1 } ?? 0)
    }

    func previousSearchMatch() {
        goToSearchMatch(search.current.map { $0 - 1 } ?? search.matches.count - 1)
    }

    /// Opens search with a query (e.g. from the library) and jumps to the first match once it's found.
    func startSearch(_ text: String) {
        search.query = text
        search.isActive = true
        jumpToFirstMatch = true
        updateSearchResults(resetPosition: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.jumpToFirstIfPending() }
    }

    /// After opening from a library search, go to the first match as soon as it's known.
    private func jumpToFirstIfPending() {
        guard jumpToFirstMatch, pdfView != nil, search.isActive, !search.matches.isEmpty else { return }
        jumpToFirstMatch = false
        goToSearchMatch(0)
    }

    func closeSearch() {
        jumpToFirstMatch = false
        search.isActive = false
        search.query = ""
    }

    // MARK: Undo / redo

    func refreshUndoState() {
        if history.canUndo != chrome.canUndo { chrome.canUndo = history.canUndo }
        if history.canRedo != chrome.canRedo { chrome.canRedo = history.canRedo }
    }

    func undo() {
        if history.canUndo { history.undo() }
        refreshUndoState()
    }

    func redo() {
        if history.canRedo { history.redo() }
        refreshUndoState()
    }

    @objc func handleUndoGesture() {
        guard tools.undoGestures else { return }
        undo()
    }

    @objc func handleRedoGesture() {
        guard tools.undoGestures else { return }
        redo()
    }

    // MARK: Saving (disk writes happen off the main thread)

    private func scheduleSave() {
        contentEdited = true
        lastEdited = Date()
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func scheduleThumbRefresh() {
        thumbWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.thumbs.inkChanged(self.pendingThumbs)
            self.pendingThumbs.removeAll()
        }
        thumbWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// `final` also refreshes the library (thumbnail + note list); used when closing the note.
    func saveNow(final: Bool = false, forcePDF: Bool = false) {
        saveWork?.cancel()
        saveWork = nil
        guard !isRestoring, !discarded else { return }

        let paths = self.paths
        let changed = pdfDirty || metaDirty || !dirtyInk.isEmpty

        if changed || forcePDF {
            paths.ensureDirectories()
            for id in dirtyInk {
                let snapshot = strokes[id] ?? []
                saveQueue.async { InkStorage.save(snapshot, pageID: id, paths: paths) }
            }
            dirtyInk.removeAll()

            if pdfDirty || forcePDF {
                writePDFAtomically()
                pdfDirty = false
            }

            if changed {
                var saved = meta
                saved.modifiedAt = Date()
                saveQueue.async { NoteStore.writeMeta(saved, to: paths) }
                metaDirty = false
                unpublishedChanges = true
                changedSinceVersion = true
            }
        }

        // Study time goes straight to disk when closing (the library reads it next).
        activity.save(wait: final)

        // Version history: a snapshot every 15 minutes of editing, and when you close the note.
        if changedSinceVersion, final || Date().timeIntervalSince(lastVersionDate ?? .distantPast) > 15 * 60 {
            changedSinceVersion = false
            lastVersionDate = Date()
            saveQueue.async { VersionStore.snapshot(paths: paths) }
        }

        if final { indexDirtyPages(urgent: false) }

        guard final, unpublishedChanges else { return }
        var saved = meta
        saved.modifiedAt = Date()
        if let firstID = meta.pages.first?.id, let page = document.page(at: 0) {
            let image = NoteExporter.thumbnail(
                page: page,
                strokes: ink(for: firstID),
                objects: objects(on: firstID),
                paths: paths,
                width: 320
            )
            store.saveThumbnail(image, for: meta.id)
        }
        saveQueue.async { NoteStore.writeMeta(saved, to: paths) }
        saveQueue.sync {}   // let pending writes land before the library reads them
        store.publish(saved)
        unpublishedChanges = false
    }

    /// Writes to a new file and swaps it in, so older versions (hard-linked) keep their copy.
    private func writePDFAtomically() {
        let fm = FileManager.default
        let temporary = paths.dir.appendingPathComponent("base-\(UUID().uuidString).pdf")
        guard document.write(to: temporary) else { return }
        if fm.fileExists(atPath: paths.pdf.path) {
            if (try? fm.replaceItemAt(paths.pdf, withItemAt: temporary)) == nil {
                try? fm.removeItem(at: temporary)
            }
        } else {
            try? fm.moveItem(at: temporary, to: paths.pdf)
        }
    }

    // MARK: Version history

    func openVersions() {
        showChatGPT = false
        showVersions = true
    }

    func closeVersions() {
        showVersions = false
        previewVersion = nil
    }

    func versions() -> [NoteVersion] {
        saveQueue.sync {}
        return VersionStore.list(paths: paths)
    }

    /// Saves a version right now (from the Version History screen).
    func saveVersionNow() {
        saveNow()
        let paths = self.paths
        saveQueue.async { VersionStore.snapshot(paths: paths) }
        saveQueue.sync {}
        lastVersionDate = Date()
        changedSinceVersion = false
    }

    /// Replaces the note with an older version. The current state is kept as a version first.
    func restore(_ version: NoteVersion) {
        contentEdited = true
        store.freshNotes.remove(meta.id)
        closeVersions()
        saveNow(final: true)
        let paths = self.paths
        saveQueue.async { VersionStore.snapshot(paths: paths) }
        saveQueue.sync {}
        isRestoring = true
        VersionStore.restore(version, into: paths)
        store.reloadNote(meta.id)
        reopenRequested = true
    }

    /// Tags the note (classwork, an exercise…), or marks it complete. It isn't an edit: the
    /// note keeps its date, and it's saved straight away.
    func setTag(_ tag: NoteTag?) {
        updateLabels { $0.tag = tag }
    }

    func setCompleted(_ done: Bool) {
        updateLabels { $0.completed = done ? Date() : nil }
    }

    // MARK: Speedrun

    /// Pages locked right now because their speedrun time is up.
    @Published private(set) var vaultedPages = Set<UUID>()

    func startSpeedrun(_ run: Speedrun) {
        var run = run
        // Each page's time counts from now: its page timer as it stands is the starting point.
        for index in run.pages.indices {
            run.pages[index].before = activity.seconds(for: run.pages[index].page)
        }
        updateLabels { $0.speedrun = run }
        startSpeedrunClock()
    }

    /// Seconds on a page's timer right now (the time spent on it).
    func pageSeconds(_ page: UUID) -> Double {
        activity.seconds(for: page)
    }

    /// The unlock button: every page opens and the speedrun ends.
    func endSpeedrun() {
        updateLabels { $0.speedrun = nil }
        refreshVault()
    }

    private func startSpeedrunClock() {
        guard meta.speedrun != nil else { return }
        // A run started before pages were timed one by one: their time counts from now.
        if meta.speedrun?.pages.contains(where: { $0.before == nil }) == true {
            updateLabels { meta in
                guard var run = meta.speedrun else { return }
                for index in run.pages.indices where run.pages[index].before == nil {
                    run.pages[index].before = activity.seconds(for: run.pages[index].page)
                    run.pages[index].vaulted = nil
                }
                meta.speedrun = run
            }
        }
        speedrunTick()
    }

    private func speedrunTick() {
        guard let run = meta.speedrun else {
            endSpeedrun()
            return
        }
        let now = Date()
        guard !run.isOver(at: now, pagesInNote: Set(meta.pages.map { $0.id })) else {
            endSpeedrun()
            store.banner = "Speedrun over: every page is open again"
            return
        }
        // Pages that have just used up their own time lock now.
        let due = run.due(pageSeconds: activity.seconds(for:))
        if !due.isEmpty {
            updateLabels { meta in
                guard var run = meta.speedrun else { return }
                for index in run.pages.indices where due.contains(run.pages[index].page) {
                    run.pages[index].vaulted = now
                }
                meta.speedrun = run
            }
        }
        refreshVault(now: now)
    }

    private func refreshVault(now: Date = Date()) {
        let vaulted = meta.speedrun?.vaulted(at: now) ?? []
        guard vaulted != vaultedPages else { return }
        let newlyLocked = vaulted.subtracting(vaultedPages)
        vaultedPages = vaulted
        for overlay in overlays.values {
            overlay.setVaulted(vaulted.contains(overlay.pageID), opens: meta.speedrun?.opens(overlay.pageID))
        }
        if let page = newlyLocked.first, let index = meta.pages.firstIndex(where: { $0.id == page }) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            store.banner = "Page \(index + 1) is vaulted: time's up"
        }
    }

    /// The marks on each page of the paper (its text, or read off the page), for a speedrun.
    func countMarks() async -> PaperMarks.Count {
        let url = paths.pdf
        let pageCount = meta.pages.count
        return await Task.detached(priority: .userInitiated) { () -> PaperMarks.Count in
            guard let document = PDFDocument(url: url) else {
                return PaperMarks.Count(perPage: Array(repeating: 0, count: pageCount), paperTotal: nil)
            }
            var texts: [String] = []
            for index in 0..<pageCount {
                guard let page = document.page(at: index) else {
                    texts.append("")
                    continue
                }
                if let text = page.string, text.trimmingCharacters(in: .whitespacesAndNewlines).count > 20 {
                    texts.append(text)
                } else {
                    texts.append(PastPaperSorter.readText(on: page) ?? "")
                }
            }
            return PaperMarks.count(pages: texts)
        }.value
    }

    private func updateLabels(_ change: (inout NoteMeta) -> Void) {
        var updated = meta
        change(&updated)
        guard updated != meta else { return }
        meta = updated
        // With other changes waiting, it goes with them (they're edits anyway).
        guard !pdfDirty, !metaDirty, dirtyInk.isEmpty else { return }
        var saved = meta
        saved.modifiedAt = store.notes.first { $0.id == meta.id }?.modifiedAt ?? meta.modifiedAt
        let paths = self.paths
        saveQueue.async { NoteStore.writeMeta(saved, to: paths) }
        store.publish(saved)
    }

    func rename(to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != meta.title else { return }
        meta.title = trimmed
        metaDirty = true
        contentEdited = true
        lastEdited = Date()
        saveNow()
    }

    // MARK: Pages

    private func structureChanged(goTo index: Int) {
        pdfDirty = true
        metaDirty = true
        chrome.pageCount = document.pageCount
        inkSelection = nil
        reloadDocumentView(keepingPage: index)
        scheduleSave()
        if search.isActive { updateSearchResults(resetPosition: false) }
    }

    /// Rebuilds the PDF view's layout after pages were added, removed or replaced.
    private func reloadDocumentView(keepingPage index: Int) {
        guard let view = pdfView else { return }
        let wasAutoScaling = view.autoScales
        let scale = view.scaleFactor
        view.document = nil
        view.document = document
        if wasAutoScaling {
            view.autoScales = true
        } else {
            view.scaleFactor = scale
        }
        view.layoutIfNeeded()
        let target = min(max(index, 0), document.pageCount - 1)
        if let page = document.page(at: target) {
            view.go(to: page)
        }
        chrome.currentPageIndex = target
    }

    /// Writing on page n of n adds page n + 1, so there is always a fresh page waiting.
    /// It's added quietly: no reload, no jump – the page you're on doesn't move.
    private func appendPageIfWritingOnLastPage(_ pageID: UUID) {
        guard tools.autoAddPages, meta.pages.last?.id == pageID,
              let last = document.page(at: document.pageCount - 1) else { return }
        let page = PaperRenderer.makePage(style: meta.paperStyle, color: meta.paperColor, size: last.bounds(for: .cropBox).size)
        let info = PageInfo(id: UUID(), kind: .template)
        // The page must be known before PDFKit asks for its ink canvas (that can happen during the insert).
        meta.pages.append(info)
        unverifiedPages.insert(info.id)
        document.insert(page, at: document.pageCount)
        pdfDirty = true
        metaDirty = true
        chrome.pageCount = document.pageCount
        scheduleSave()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.verifyNewPages() }
    }

    /// A new page on screen without an ink canvas would ignore the Pencil. If PDFKit didn't
    /// give it one, rebuild the page views invisibly once you've stopped writing and scrolling.
    private func verifyNewPages() {
        guard !unverifiedPages.isEmpty, let view = pdfView else { return }
        for page in view.visiblePages {
            let index = document.index(for: page)
            guard index != NSNotFound, index < meta.pages.count else { continue }
            let id = meta.pages[index].id
            guard unverifiedPages.contains(id) else { continue }
            if let overlay = overlays[id], overlay.window != nil {
                unverifiedPages.remove(id)
            } else {
                scheduleSeamlessReload(after: 0)
                return
            }
        }
    }

    private func scheduleSeamlessReload(after delay: TimeInterval) {
        repairWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.seamlessReload() }
        repairWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func seamlessReload() {
        guard let view = pdfView as? NotePDFView else { return }
        if inputActive || view.isScrolling {
            scheduleSeamlessReload(after: 0.4)
            return
        }
        // A snapshot covers the swap, and the exact scroll position is put back underneath it.
        let cover = view.snapshotView(afterScreenUpdates: false)
        if let cover = cover {
            if let host = view.superview {
                cover.frame = view.frame
                host.insertSubview(cover, aboveSubview: view)
            } else {
                cover.frame = view.bounds
                view.addSubview(cover)
            }
        }
        let offset = view.scrollOffset
        let wasAutoScaling = view.autoScales
        let scale = view.scaleFactor
        view.document = nil
        view.document = document
        if wasAutoScaling {
            view.autoScales = true
        } else {
            view.scaleFactor = scale
        }
        view.layoutIfNeeded()
        if let offset = offset { view.restore(scrollOffset: offset) }
        unverifiedPages.removeAll()
        DispatchQueue.main.async {
            if let offset = offset { view.restore(scrollOffset: offset) }
            UIView.animate(withDuration: 0.12, delay: 0.05, options: [.curveEaseOut]) {
                cover?.alpha = 0
            } completion: { _ in
                cover?.removeFromSuperview()
            }
        }
    }

    func addPage(after index: Int? = nil) {
        let at = min(max((index ?? chrome.currentPageIndex) + 1, 0), document.pageCount)
        let reference = document.page(at: max(0, at - 1))
        let size = reference?.bounds(for: .cropBox).size ?? meta.pageSize.size
        let page = PaperRenderer.makePage(style: meta.paperStyle, color: meta.paperColor, size: size)
        document.insert(page, at: at)
        meta.pages.insert(PageInfo(id: UUID(), kind: .template), at: at)
        showPaperPicker = false
        structureChanged(goTo: at)
    }

    /// Older photo imports have the picture baked into the PDF. Make a separate
    /// movable copy, keeping the original paper and all annotations untouched.
    func canCopyPrintedPage(at index: Int) -> Bool {
        guard meta.pages.indices.contains(index) else { return false }
        let info = meta.pages[index]
        return info.kind == .imported && info.sourcePhotoID == nil && !vaultedPages.contains(info.id)
    }

    func copyPrintedPageAsImage(at index: Int) {
        guard canCopyPrintedPage(at: index), let page = document.page(at: index) else { return }
        let size = NoteExporter.pageRect(page).size
        guard size.width > 0, size.height > 0 else { return }
        let longest: CGFloat = 2400
        let image = page.thumbnail(of: CGSize(width: longest, height: longest), for: .cropBox)
        let id = UUID()
        let info = PageInfo(id: UUID(), kind: .imported, sourcePhotoID: id)
        let box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.1, dy: size.height * 0.1)
        let photo = PageObject(id: id, pageID: info.id, kind: .image,
                               frame: ImagePlacement.fit(image.size, in: box), text: "", fontSize: 18, colorHex: "000000")
        paths.ensureDirectories()
        do {
            guard let data = Self.downscaled(image, maxDimension: longest).jpegData(compressionQuality: 0.93)
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: paths.image(id), options: .atomic)
        } catch {
            store.banner = "Couldn’t save a copy of this page."
            return
        }
        let blank = PaperRenderer.makePage(style: .blank, color: .white, size: size)
        meta.pages.insert(info, at: index + 1)
        meta.objects.append(photo)
        document.insert(blank, at: index + 1)
        showPaperPicker = false
        tools.tool = .lasso
        structureChanged(goTo: index + 1)
        selectObject(id)
        searchDirty.insert(info.id)
        scheduleIndexing()
        store.banner = "Movable copy on the next page. The original is unchanged."
    }

    func duplicatePage(at index: Int) {
        guard index < meta.pages.count,
              let copy = document.page(at: index)?.copy() as? PDFPage else { return }
        let sourceID = meta.pages[index].id
        let newID = UUID()
        document.insert(copy, at: index + 1)
        meta.pages.insert(PageInfo(id: newID, kind: meta.pages[index].kind), at: index + 1)

        strokes[newID] = ink(for: sourceID).map { stroke in
            var duplicate = stroke
            duplicate.id = UUID()
            return duplicate
        }
        dirtyInk.insert(newID)

        for object in objects(on: sourceID) {
            var duplicate = object
            duplicate.id = UUID()
            duplicate.pageID = newID
            if object.hasImage {
                do {
                    try FileManager.default.copyItem(at: paths.image(object.id), to: paths.image(duplicate.id))
                } catch {
                    store.banner = "Couldn’t copy an image on this page."
                    continue
                }
                if object.id == meta.pages[index].sourcePhotoID {
                    meta.pages[index + 1].sourcePhotoID = duplicate.id
                }
                searchDirty.insert(newID)
                scheduleIndexing()
            }
            meta.objects.append(duplicate)
        }
        structureChanged(goTo: index + 1)
    }

    func deletePage(at index: Int) {
        guard index < meta.pages.count else { return }
        if meta.pages.count == 1 {
            clearPage(at: index)
            return
        }
        let id = meta.pages[index].id
        document.removePage(at: index)
        meta.pages.remove(at: index)
        removeObjects { $0.pageID == id }
        strokes[id] = nil
        dirtyInk.remove(id)
        overlays[id] = nil
        let paths = self.paths
        saveQueue.async {
            try? FileManager.default.removeItem(at: paths.ink(id))
            try? FileManager.default.removeItem(at: paths.drawing(id))
        }
        history.removeAllActions()
        refreshUndoState()
        structureChanged(goTo: min(index, document.pageCount - 1))
    }

    func movePage(at index: Int, by offset: Int) {
        let destination = index + offset
        guard index >= 0, index < meta.pages.count, destination >= 0, destination < meta.pages.count,
              let page = document.page(at: index) else { return }
        document.removePage(at: index)
        document.insert(page, at: destination)
        let info = meta.pages.remove(at: index)
        meta.pages.insert(info, at: destination)
        structureChanged(goTo: destination)
    }

    func clearPage(at index: Int) {
        guard index < meta.pages.count else { return }
        let id = meta.pages[index].id
        let previous = ink(for: id)
        if !previous.isEmpty {
            applyInk(pageID: id, [], previous: previous, actionName: "Clear Page", fromCanvas: false)
        }
        // Clearing annotations on a scanned page keeps its original image.
        let scan = meta.pages[index].sourcePhotoID
        if meta.objects.contains(where: { $0.pageID == id && $0.id != scan }) {
            removeObjects { $0.pageID == id && $0.id != scan }
            overlays[id]?.reloadObjects(objects(on: id))
            thumbs.pageChanged(id)
        }
        scheduleSave()
    }

    /// Appends all pages of another PDF to the end of this note.
    func appendPDF(at url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let other = PDFDocument(url: url), other.pageCount > 0 else { return false }
        if other.isLocked && !other.unlock(withPassword: "") { return false }

        let firstNew = document.pageCount
        for index in 0..<other.pageCount {
            guard let page = other.page(at: index)?.copy() as? PDFPage else { continue }
            document.insert(page, at: document.pageCount)
            meta.pages.append(PageInfo(id: UUID(), kind: .imported))
        }
        showPaperPicker = false
        structureChanged(goTo: firstNew)
        return true
    }

    func updatePaper(style: PaperStyle, color: PaperColor, size: PageSizePreset, applyToExisting: Bool) {
        meta.paperStyle = style
        meta.paperColor = color
        meta.pageSize = size
        metaDirty = true

        if applyToExisting {
            for (index, info) in meta.pages.enumerated() where info.kind == .template {
                guard let old = document.page(at: index) else { continue }
                let replacement = PaperRenderer.makePage(style: style, color: color, size: old.bounds(for: .cropBox).size)
                document.removePage(at: index)
                document.insert(replacement, at: index)
                thumbs.pageChanged(info.id)
            }
            structureChanged(goTo: chrome.currentPageIndex)
        } else {
            scheduleSave()
        }
    }

    // MARK: Thumbnails

    func thumbnailInputs(pageID: UUID) -> (page: PDFPage, pageSize: CGSize, strokes: [InkStroke], objects: [PageObject])? {
        guard let index = meta.pages.firstIndex(where: { $0.id == pageID }),
              let page = document.page(at: index) else { return nil }
        return (page, page.bounds(for: .cropBox).size, ink(for: pageID), objects(on: pageID))
    }

    // MARK: Objects (text boxes & images)

    func objects(on pageID: UUID) -> [PageObject] {
        meta.objects.filter { $0.pageID == pageID }.map(withTyping)
    }

    /// Text being typed into a box right now; it goes into the note when typing ends. (Kept
    /// apart so each keystroke doesn't redraw the whole editor.)
    private var typing: [UUID: (text: String, frame: CGRect)] = [:]

    func textObjectChanged(_ object: PageObject) {
        typing[object.id] = (object.text, object.frame)
    }

    private func withTyping(_ object: PageObject) -> PageObject {
        guard let typed = typing[object.id] else { return object }
        var object = object
        object.text = typed.text
        object.frame = typed.frame
        return object
    }

    func image(for object: PageObject) -> UIImage? {
        let key = object.id.uuidString as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        guard let image = UIImage(contentsOfFile: paths.image(object.id).path) else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }

    var selectedObject: PageObject? {
        guard let id = selectedObjectID else { return nil }
        return meta.objects.first { $0.id == id }.map(withTyping)
    }

    func selectObject(_ id: UUID?) {
        guard id != selectedObjectID else { return }
        if id != nil { clearInkSelection() }
        selectedObjectID = id
        for overlay in overlays.values {
            overlay.setSelected(id)
        }
    }

    private func pageSize(of pageID: UUID) -> CGSize? {
        guard let index = meta.pages.firstIndex(where: { $0.id == pageID }),
              let page = document.page(at: index) else { return nil }
        return page.bounds(for: .cropBox).size
    }

    /// Text tool: a tap on the page starts a text box right there.
    func addTextBox(pageID: UUID, at point: CGPoint) {
        guard let size = pageSize(of: pageID) else { return }
        let width = min(320, max(140, size.width - point.x - 24))
        let frame = CGRect(
            x: max(8, min(point.x - 6, size.width - width - 8)),
            y: max(8, min(point.y - 22, size.height - 52)),
            width: width,
            height: 44
        )
        // A new box looks like the last one you styled.
        let object = PageObject(id: UUID(), pageID: pageID, kind: .text, frame: frame,
                                text: "", fontSize: tools.textSize, colorHex: tools.textColor ?? tools.pen.colorHex,
                                textStyle: tools.textStyle)
        meta.objects.append(object)
        metaDirty = true
        showPaperPicker = false
        overlays[pageID]?.reloadObjects(objects(on: pageID))
        overlays[pageID]?.apply(tools: tools)
        selectObject(object.id)
        overlays[pageID]?.beginEditing(object.id)
        appendPageIfWritingOnLastPage(pageID)
        scheduleSave()
    }

    /// A finished (not editing) text box sized to fit its text, placed next to or over `bounds`.
    private func addTextObject(pageID: UUID, text: String, near bounds: CGRect, placeRight: Bool, fontSize: CGFloat, colorHex: String) {
        guard let size = pageSize(of: pageID) else { return }
        let font = UIFont.systemFont(ofSize: fontSize)
        let maxWidth = max(120, size.width - 32)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        let width = min(maxWidth, ceil(measured.width) + 16)
        let height = ceil(measured.height) + 16

        var origin: CGPoint
        if placeRight && bounds.maxX + 10 + width <= size.width - 8 {
            origin = CGPoint(x: bounds.maxX + 10, y: bounds.midY - height / 2)
        } else if placeRight {
            origin = CGPoint(x: bounds.minX, y: bounds.maxY + 6)
        } else {
            origin = CGPoint(x: bounds.minX - 6, y: bounds.minY - 6)
        }
        origin.x = min(max(8, origin.x), size.width - width - 8)
        origin.y = min(max(8, origin.y), size.height - height - 8)

        let object = PageObject(id: UUID(), pageID: pageID, kind: .text,
                                frame: CGRect(origin: origin, size: CGSize(width: width, height: height)),
                                text: text, fontSize: fontSize, colorHex: colorHex)
        meta.objects.append(object)
        metaDirty = true
        overlays[pageID]?.reloadObjects(objects(on: pageID))
        thumbs.pageChanged(pageID)
        scheduleSave()
    }

    func addImage(_ image: UIImage) {
        let index = chrome.currentPageIndex
        guard meta.pages.indices.contains(index) else { return }
        let pageID = meta.pages[index].id
        var center: CGPoint?
        if let canvas = overlays[pageID]?.ink, let view = pdfView, canvas.window != nil {
            let visible = canvas.convert(view.bounds, from: view).intersection(canvas.bounds)
            if !visible.isNull { center = CGPoint(x: visible.midX, y: visible.midY) }
        }
        addImage(image, pageID: pageID, at: center)
    }

    func addImage(_ image: UIImage, pageID: UUID, at point: CGPoint? = nil) {
        guard let pageSize = pageSize(of: pageID), pageSize.width > 0, pageSize.height > 0 else { return }

        guard !vaultedPages.contains(pageID) else {
            store.errorMessage = "This page is locked."
            return
        }
        let prepared = Self.downscaled(image, maxDimension: 2400)
        guard let data = prepared.jpegData(compressionQuality: 0.91) else {
            store.banner = "Couldn’t read this photo."
            return
        }

        let width = min(pageSize.width * 0.6, max(120, prepared.size.width))
        let height = min(pageSize.height * 0.9, width * prepared.size.height / max(prepared.size.width, 1))
        let fittedWidth = height * prepared.size.width / max(prepared.size.height, 1)
        let center = point ?? CGPoint(x: pageSize.width / 2, y: pageSize.height / 2)
        let x = max(0, min(center.x - fittedWidth / 2, pageSize.width - fittedWidth))
        let y = max(0, min(center.y - height / 2, pageSize.height - height))
        let object = PageObject(
            id: UUID(),
            pageID: pageID,
            kind: .image,
            frame: CGRect(x: x, y: y, width: fittedWidth, height: height),
            text: "",
            fontSize: 18,
            colorHex: "000000"
        )

        paths.ensureDirectories()
        do {
            try data.write(to: paths.image(object.id), options: .atomic)
        } catch {
            store.banner = "Couldn’t save this photo. Check the available storage."
            return
        }

        meta.objects.append(object)
        metaDirty = true
        showPaperPicker = false
        searchDirty.insert(pageID)
        scheduleIndexing()
        tools.tool = .lasso
        overlays[pageID]?.apply(tools: tools)
        overlays[pageID]?.reloadObjects(objects(on: pageID))
        selectObject(object.id)
        thumbs.pageChanged(pageID)
        scheduleSave()
    }

    func fitSelectedImage() {
        guard let object = selectedObject, object.hasImage, let size = pageSize(of: object.pageID),
              let image = image(for: object) else { return }
        let box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.06, dy: size.height * 0.06)
        let fit = ImagePlacement.fit(image.size, in: box)
        updateSelectedObject { $0.frame = fit }
    }

    /// Called by the page overlay when the user finishes moving, resizing or editing an object.
    func commitObject(_ object: PageObject) {
        typing[object.id] = nil
        guard let index = meta.objects.firstIndex(where: { $0.id == object.id }) else { return }
        if object.kind == .text, object.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            removeObject(id: object.id)
            return
        }
        meta.objects[index] = object
        metaDirty = true
        thumbs.pageChanged(object.pageID)
        if search.isActive { updateSearchResults(resetPosition: false) }
        scheduleSave()
    }

    func updateSelectedObject(_ change: (inout PageObject) -> Void) {
        guard let id = selectedObjectID,
              let index = meta.objects.firstIndex(where: { $0.id == id }) else { return }
        var object = withTyping(meta.objects[index])
        change(&object)
        meta.objects[index] = object
        if typing[id] != nil { typing[id] = (object.text, object.frame) }
        metaDirty = true
        overlays[object.pageID]?.reloadObjects(objects(on: object.pageID))
        thumbs.pageChanged(object.pageID)
        if search.isActive { updateSearchResults(resetPosition: false) }
        scheduleSave()
    }

    /// Restyles the selected text box. New text boxes start with the same font, size and
    /// colour (not its fill or border).
    func styleSelectedText(_ change: (inout PageObject) -> Void) {
        updateSelectedObject(change)
        guard let object = selectedObject, object.kind == .text else { return }
        var remembered = object.textStyle ?? TextBoxStyle()
        remembered.fillHex = nil
        remembered.borderHex = nil
        tools.textStyle = remembered
        tools.textSize = object.fontSize
        tools.textColor = object.colorHex
    }

    func deleteSelectedObject() {
        guard let id = selectedObjectID else { return }
        removeObject(id: id)
    }

    private func removeObject(id: UUID) {
        typing[id] = nil
        guard let object = meta.objects.first(where: { $0.id == id }) else { return }
        meta.objects.removeAll { $0.id == id }
        if let page = meta.pages.firstIndex(where: { $0.sourcePhotoID == id }) {
            meta.pages[page].sourcePhotoID = nil
            meta.pages[page].kind = .template
        }
        if object.hasImage {
            try? FileManager.default.removeItem(at: paths.image(id))
            imageCache.removeObject(forKey: id.uuidString as NSString)
        }
        if selectedObjectID == id { selectedObjectID = nil }
        overlays[object.pageID]?.reloadObjects(objects(on: object.pageID))
        thumbs.pageChanged(object.pageID)
        metaDirty = true
        if search.isActive { updateSearchResults(resetPosition: false) }
        scheduleSave()
    }

    private func removeObjects(where predicate: (PageObject) -> Bool) {
        for object in meta.objects where predicate(object) && object.hasImage {
            try? FileManager.default.removeItem(at: paths.image(object.id))
        }
        meta.objects.removeAll(where: predicate)
        if let id = selectedObjectID, !meta.objects.contains(where: { $0.id == id }) {
            selectedObjectID = nil
        }
        metaDirty = true
    }

    static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension || image.imageOrientation != .up || image.scale != 1 else { return image }
        let ratio = min(image.scale, maxDimension / max(1, longest))
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: Export

    func export(_ kind: ShareKind, completion: @escaping ([URL]?) -> Void) {
        saveNow(forcePDF: true)
        saveQueue.sync {}   // ink files must be on disk before packing an .inkwell
        isBusy = true
        busyMessage = kind == .inkwell ? "Packing note…" : (kind == .pdf ? "Rendering PDF…" : "Rendering pages…")

        let snapshotMeta = meta
        let snapshotPaths = paths
        var snapshotInk: [UUID: [InkStroke]] = [:]
        for info in meta.pages {
            snapshotInk[info.id] = ink(for: info.id)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let urls = NoteExporter.export(kind: kind, meta: snapshotMeta, paths: snapshotPaths, strokes: snapshotInk)
            DispatchQueue.main.async {
                self.isBusy = false
                completion(urls)
            }
        }
    }
}
