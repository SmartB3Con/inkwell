import SwiftUI
import PDFKit
import UIKit.UIGestureRecognizerSubclass

/// PDFView subclass that keeps the zoom limits relative to "fit width" (Notability-style 100%)
/// and makes sure the Apple Pencil writes instead of scrolling.
final class NotePDFView: PDFView {
    /// When finger drawing is on, scrolling needs two fingers so one finger can draw.
    var twoFingerScroll = false {
        didSet { configureScrolling() }
    }

    /// The Hand tool lets the Pencil scroll too.
    var allowsPencilScroll = false {
        didSet { configureScrolling() }
    }

    private weak var cachedScrollView: UIScrollView?

    /// Also listens for Pencil double-taps and squeezes on the whole window, so they work with
    /// the Pencil over the toolbar too. Set by the note; moves with the view between windows.
    var windowPencilInteraction: UIPencilInteraction? {
        didSet {
            if let old = oldValue { old.view?.removeInteraction(old) }
            installWindowPencilInteraction()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installWindowPencilInteraction()
    }

    private func installWindowPencilInteraction() {
        guard let interaction = windowPencilInteraction, interaction.view !== window else { return }
        interaction.view?.removeInteraction(interaction)
        window?.addInteraction(interaction)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configureScrolling()

        let fit = scaleFactorForSizeToFit
        guard fit > 0 else { return }
        let lowest = fit * 0.35
        let highest = fit * 8
        if abs(minScaleFactor - lowest) > 0.0001 { minScaleFactor = lowest }
        if abs(maxScaleFactor - highest) > 0.0001 { maxScaleFactor = highest }
    }

    /// True while the pages are being dragged, gliding or pinched.
    var isScrolling: Bool {
        guard let scroll = pageScrollView() else { return false }
        return scroll.isDragging || scroll.isDecelerating || scroll.isZooming || scroll.isZoomBouncing
    }

    /// The exact scroll position, so a reload can put the pages back where they were.
    var scrollOffset: CGPoint? { pageScrollView()?.contentOffset }

    func restore(scrollOffset offset: CGPoint) {
        guard let scroll = pageScrollView() else { return }
        let inset = scroll.adjustedContentInset
        let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
        let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
        let clamped = CGPoint(x: min(max(offset.x, -inset.left), maxX), y: min(max(offset.y, -inset.top), maxY))
        scroll.setContentOffset(clamped, animated: false)
    }

    /// Scrolls the pages by `dy` points, as far as they go. Returns how far they moved.
    @discardableResult
    func scrollPages(by dy: CGFloat) -> CGFloat {
        guard let scroll = pageScrollView() else { return 0 }
        let inset = scroll.adjustedContentInset
        let minY = -inset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
        let target = min(max(scroll.contentOffset.y + dy, minY), maxY)
        let moved = target - scroll.contentOffset.y
        guard abs(moved) > 0.01 else { return 0 }
        scroll.contentOffset.y = target
        return moved
    }

    /// Stops momentum scrolling. Returns true if the page was still moving.
    func haltScrolling() -> Bool {
        guard let scroll = pageScrollView(), scroll.isDecelerating || scroll.isDragging else { return false }
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        return true
    }

    private func configureScrolling() {
        guard let scroll = pageScrollView() else { return }
        var types = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        if allowsPencilScroll {
            types.append(NSNumber(value: UITouch.TouchType.pencil.rawValue))
        }
        if scroll.panGestureRecognizer.allowedTouchTypes != types {
            scroll.panGestureRecognizer.allowedTouchTypes = types
        }
        let touches = twoFingerScroll ? 2 : 1
        if scroll.panGestureRecognizer.minimumNumberOfTouches != touches {
            scroll.panGestureRecognizer.minimumNumberOfTouches = touches
        }
        // A hand brushing the status bar (clock, battery) would otherwise send the note flying
        // back to page 1. First Page in the page menu still goes there.
        if scroll.scrollsToTop {
            scroll.scrollsToTop = false
        }
    }

    /// Breadth-first search so we find PDFView's own scroll view first.
    private func pageScrollView() -> UIScrollView? {
        if let cached = cachedScrollView, cached.isDescendant(of: self) { return cached }
        var queue: [UIView] = subviews
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scroll = view as? UIScrollView {
                cachedScrollView = scroll
                return scroll
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }
}

/// Watches every touch on the pages (finger or Pencil) without ever recognising, so nothing
/// else is affected. Used to tell when you're actually studying.
final class PresenceRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onActivity: (CGPoint) -> Void
    private var lastReport: TimeInterval = 0

    init(onActivity: @escaping (CGPoint) -> Void) {
        self.onActivity = onActivity
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        report(touches, force: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        report(touches, force: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        report(touches, force: true)
        finishIfDone(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finishIfDone(event)
    }

    private func finishIfDone(_ event: UIEvent) {
        let active = event.allTouches?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !active { state = .failed }
    }

    private func report(_ touches: Set<UITouch>, force: Bool) {
        let now = CACurrentMediaTime()
        guard force || now - lastReport > 1, let touch = touches.first, let view = view else { return }
        lastReport = now
        onActivity(touch.location(in: view))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// The scrolling, zooming page stack. PDFView provides continuous scrolling, pinch zoom and
/// double-tap zoom; every page gets a vector ink canvas through the overlay provider.
struct PDFEditorView: UIViewRepresentable {
    let session: NoteSession

    func makeUIView(context: Context) -> NotePDFView {
        let view = NotePDFView()
        view.backgroundColor = Theme.canvasBackground
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        // Pages sit edge to edge with no gap, so you can write straight from one into the next.
        // (With page breaks off, PDFKit keeps a fixed 10 pt margin round every page – so breaks
        // stay on with zero margins.) Each page draws a hairline along its bottom edge.
        view.displaysPageBreaks = true
        view.pageBreakMargins = .zero
        view.pageShadowsEnabled = false
        view.autoScales = true
        view.pageOverlayViewProvider = session
        // Required for overlays: without it PDFView swallows the touches as scroll/zoom.
        view.isInMarkupMode = true
        view.document = session.document
        view.twoFingerScroll = session.tools.fingerDrawing
        view.allowsPencilScroll = session.tools.tool == .hand
        session.attach(pdfView: view)

        view.addInteraction(session.makePencilInteraction())
        view.windowPencilInteraction = session.makePencilInteraction()

        // Study time: notice touches and the Pencil hovering, without getting in the way.
        let presence = PresenceRecognizer { [weak session, weak view] point in
            guard let session = session, let view = view else { return }
            session.noteEngagement(at: point, in: view)
        }
        view.addGestureRecognizer(presence)
        let hover = UIHoverGestureRecognizer(target: session, action: #selector(NoteSession.handleHover(_:)))
        hover.delegate = session
        view.addGestureRecognizer(hover)

        // Notability-style gestures: two-finger tap = undo, three-finger tap = redo.
        let undoTap = UITapGestureRecognizer(target: session, action: #selector(NoteSession.handleUndoGesture))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        view.addGestureRecognizer(undoTap)

        let redoTap = UITapGestureRecognizer(target: session, action: #selector(NoteSession.handleRedoGesture))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        view.addGestureRecognizer(redoTap)

        return view
    }

    func updateUIView(_ uiView: NotePDFView, context: Context) {}
}
