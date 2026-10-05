import SwiftUI
import PDFKit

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
        // Each page draws a hairline along its bottom edge (PageOverlayView).
        view.displaysPageBreaks = false
        view.pageShadowsEnabled = false
        view.autoScales = true
        view.pageOverlayViewProvider = session
        // Required for overlays: without it PDFView swallows the touches as scroll/zoom.
        view.isInMarkupMode = true
        view.document = session.document
        view.twoFingerScroll = session.tools.fingerDrawing
        view.allowsPencilScroll = session.tools.tool == .hand
        session.attach(pdfView: view)

        let pencil = UIPencilInteraction()
        pencil.delegate = session
        view.addInteraction(pencil)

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
