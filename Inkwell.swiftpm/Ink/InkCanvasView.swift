import UIKit
import UIKit.UIGestureRecognizerSubclass

protocol InkCanvasDelegate: AnyObject {
    /// Return false to swallow the touch (used to stop a scrolling page without drawing).
    func inkCanvasShouldBeginInput(_ canvas: InkCanvasView) -> Bool
    func inkCanvas(_ canvas: InkCanvasView, didCommit strokes: [InkStroke], replacing previous: [InkStroke], actionName: String)
    /// Returns true if this touch let go of a selection somewhere else (another page's ink, a
    /// text box or picture), so a plain tap only deselects and leaves no dot. A touch that
    /// grabs the selection keeps its parts on other pages selected.
    func inkCanvasDidBeginInput(_ canvas: InkCanvasView, grabbingSelection: Bool) -> Bool
    func inkCanvasSelectionDidChange(_ canvas: InkCanvasView)
    func inkCanvas(_ canvas: InkCanvasView, didRequestTextAt point: CGPoint)
    func inkCanvas(_ canvas: InkCanvasView, didTapSelectAt point: CGPoint, allowPaste: Bool)
    /// The eraser left this page: erase on whichever page is under this point (window coordinates).
    func inkCanvas(_ canvas: InkCanvasView, eraseAtWindowPoint point: CGPoint)
    /// The eraser was lifted: neighbouring pages it crossed should commit their changes.
    func inkCanvasDidFinishErasing(_ canvas: InkCanvasView)
    /// A stroke left this page: continue it on whichever page is under this point (window coordinates).
    func inkCanvas(_ canvas: InkCanvasView, carryInkTo point: CGPoint, pressure: Float, template: InkStroke)
    /// The stroke came back onto the page it started on (window coordinates of the crossing).
    func inkCanvas(_ canvas: InkCanvasView, didReturnInkAt point: CGPoint)
    /// The Pencil was lifted (or the input was cancelled).
    func inkCanvasDidEndInput(_ canvas: InkCanvasView, cancelled: Bool)
    /// A selection is being moved: float this picture of it above every page (window coordinates)
    /// so it can cross onto another page. A nil image moves the current one; a nil frame removes it.
    func inkCanvas(_ canvas: InkCanvasView, dragGhost image: UIImage?, windowFrame: CGRect?)
    /// A moved selection was let go with its centre off this page. Returns true if the page
    /// under that point (window coordinates) took the strokes.
    func inkCanvas(_ canvas: InkCanvasView, handOver strokes: [InkStroke], droppedAt windowPoint: CGPoint) -> Bool
    /// Whole strokes written across the page border were erased here: erase their pieces on
    /// the other pages too.
    func inkCanvas(_ canvas: InkCanvasView, didEraseLinked links: Set<UUID>)
    /// A lasso was closed (window coordinates): it can reach over the page border, so the other
    /// pages select what it catches too.
    func inkCanvas(_ canvas: InkCanvasView, didCloseLassoAt windowPoints: [CGPoint])
    /// The selection is being moved (`offset` in page points; the touch in window coordinates):
    /// its parts on other pages move with it.
    func inkCanvas(_ canvas: InkCanvasView, movingSelection phase: SelectionMovePhase, by offset: CGVector, at windowPoint: CGPoint)
}

/// Moving a selection that can have parts on several pages.
enum SelectionMovePhase {
    case began, moved
    /// Let go: the parts on the other pages are put down first…
    case ending
    /// …then this one, all in one Undo.
    case ended
    case cancelled
}

/// Snapshot of the current tool, pushed into every page canvas.
struct InkToolConfig: Equatable {
    enum Mode: Equatable {
        case ink, eraser, lasso, text, none
    }

    var mode: Mode = .ink
    var kind: InkKind = .pen
    var style: PenStyle = .ballpoint
    var color: UInt32 = 0x000000
    var width: Float = 2.4
    var pressure = true
    var prediction = false
    var shapeRecognition = true
    var shapeAlignment = true
    var partialEraser = true
    var eraserSize: CGFloat = 10      // radius in screen points
    var fingerDrawing = false
}

// MARK: - Input

/// Receives Pencil touches immediately (like PencilKit), so the scroll view can't delay or steal them.
/// Finger touches are ignored unless finger drawing is on or they grab a selection / shape handle,
/// so one finger still scrolls and a resting palm never blocks the Pencil.
final class InkInputRecognizer: UIGestureRecognizer {
    weak var canvas: InkCanvasView?
    private var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let current = tracked {
            if current.type == .direct, touches.contains(where: { $0.type == .direct }) {
                // A second finger means scroll / zoom: give up the stroke.
                canvas?.inputCancelled()
                tracked = nil
                state = .cancelled
            } else {
                for touch in touches { ignore(touch, for: event) }
            }
            return
        }
        // Already cancelled/ended in this touch sequence: wait for the reset.
        guard state == .possible else {
            for touch in touches { ignore(touch, for: event) }
            return
        }

        guard let touch = touches.first(where: { $0.type == .pencil }) ?? touches.first else { return }
        if touch.type == .direct, canvas?.acceptsFingerTouch(at: touch.location(in: canvas)) != true {
            for other in touches { ignore(other, for: event) }
            return
        }
        // Touching a page that is still gliding only stops it; the next touch writes.
        if canvas?.shouldBeginInput() == false {
            for other in touches { ignore(other, for: event) }
            return
        }

        tracked = touch
        for other in touches where other !== touch {
            ignore(other, for: event)
        }
        canvas?.inputBegan(touch, event: event)
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        canvas?.inputMoved(touch, event: event)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        canvas?.inputEnded(touch, event: event)
        tracked = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        canvas?.inputCancelled()
        tracked = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
    }
}

// MARK: - Canvas

/// Vector ink for one page. Every stroke is its own small CAShapeLayer built by `InkGeometry`.
/// The live stroke's layer simply becomes the finished stroke's layer, so what you see while
/// writing is exactly what stays on the page. Ink is clipped to the page edge.
final class InkCanvasView: UIView {
    let pageID: UUID
    weak var delegate: InkCanvasDelegate?

    /// Lets touches through to text boxes / images sitting underneath the ink.
    var passthrough: ((CGPoint) -> Bool)?

    var config = InkToolConfig() {
        didSet {
            if config != oldValue { configDidChange(from: oldValue) }
        }
    }

    private(set) var strokes: [InkStroke] = []
    private(set) var selectedIDs = Set<UUID>()
    var selectionCount: Int { selectedIDs.count }

    private let highlightContainer = CALayer()
    private let inkContainer = CALayer()
    private let selectionLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let lassoLayer = CAShapeLayer()
    private let cursorLayer = CAShapeLayer()
    private let guideLayer = CAShapeLayer()
    private var alignment = ShapeAlignment()
    private var movingBox = CGRect.null
    private var heldOutline: [InkPoint] = []
    private var heldPoint = CGPoint.zero
    private var strokeLayers: [UUID: CAShapeLayer] = [:]
    private var renderScale: CGFloat = UIScreen.main.scale

    private let input = InkInputRecognizer()
    private let textTap = UITapGestureRecognizer()

    /// Screen points per page point (changes with zoom).
    private var zoom: CGFloat = 1

    // Live ink. A stroke that leaves and re-enters the page is split into pieces at the edge.
    private var liveLayer: CAShapeLayer?
    private var liveTemplate: InkStroke?
    private var livePoints: [InkPoint] = []
    private var finishedPieces: [(stroke: InkStroke, layer: CAShapeLayer)] = []
    private var lastSample: CGPoint?
    private var lastSampleInside = true
    private var smoothedPressure: Float = 0.5
    /// This page is drawing a stroke that started on the page above or below.
    private var isCarrying = false
    /// The stroke being written has left this page (its pieces get linked).
    private var didCarry = false
    /// Strokes written across pages erased whole during this eraser stroke (already passed on).
    private var erasedLinks = Set<UUID>()
    /// This page's part of a selection is moving with another page's part.
    private var isFollowing = false

    /// Speedrun vault: nothing can be written, erased, moved or dropped here. A stroke already
    /// going when the page locks still finishes.
    var isLocked = false {
        didSet { if isLocked != oldValue { applyLock() } }
    }

    private func applyLock() {
        guard input.state != .began && input.state != .changed else { return }   // inputEnded applies it
        input.isEnabled = !isLocked && (config.mode == .ink || config.mode == .eraser || config.mode == .lasso)
        textTap.isEnabled = !isLocked && config.mode == .text
        if isLocked { clearSelection() }
    }

    // Draw & hold shapes
    private static let holdDelay: TimeInterval = 0.35
    private var holdWork: DispatchWorkItem?
    private var holdAnchor: CGPoint = .zero
    private var didSnapShape = false
    private var snappedLineStart: CGPoint?
    /// This touch let go of a selection: if it turns out to be just a tap, it leaves no dot.
    private var touchDismissedSelection = false

    // Eraser
    private var strokesBeforeErase: [InkStroke]?
    private var lastErasePoint: CGPoint?

    // Lasso / selection / shape editing
    private enum DragMode {
        case none, move, scale, lineStart, lineEnd
    }
    private struct LineEdit {
        var id: UUID
        var start: CGPoint
        var end: CGPoint
    }
    private var lassoPoints: [CGPoint] = []
    private var selectionRect: CGRect = .null
    private var lineEdit: LineEdit?
    private var isOutlineSelected = false
    private var lastHoverPoint: CGPoint?
    private var hoverMovePending = false
    private var hoverMoving = false

    private var scaleCorner = 2
    private var dragMode: DragMode = .none
    private var dragStart: CGPoint = .zero
    private var dragTransform: CGAffineTransform = .identity
    private var dragOrigins: [UUID: CGPoint] = [:]
    private var strokesBeforeDrag: [InkStroke]?
    private var lineEditBeforeDrag: LineEdit?
    /// Where the floating copy of a moving selection started (null when not floating).
    private var ghostRect: CGRect = .null

    private static let noActions: [String: CAAction] = [
        "path": NSNull(), "position": NSNull(), "bounds": NSNull(), "frame": NSNull(),
        "transform": NSNull(), "opacity": NSNull(), "hidden": NSNull(), "contents": NSNull(),
        "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(),
        "fillColor": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(),
        "lineDashPattern": NSNull(), "contentsScale": NSNull()
    ]

    init(pageID: UUID, frame: CGRect) {
        self.pageID = pageID
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        clipsToBounds = true      // nothing is ever drawn outside the page

        for container in [highlightContainer, inkContainer] {
            container.actions = Self.noActions
            layer.addSublayer(container)
        }

        let accent = Theme.uiAccent
        selectionLayer.fillColor = accent.withAlphaComponent(0.05).cgColor
        selectionLayer.strokeColor = accent.cgColor
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = accent.cgColor
        lassoLayer.fillColor = accent.withAlphaComponent(0.05).cgColor
        lassoLayer.strokeColor = accent.cgColor
        guideLayer.strokeColor = UIColor.systemTeal.cgColor
        guideLayer.fillColor = nil
        for overlay in [guideLayer, selectionLayer, handleLayer, lassoLayer, cursorLayer] {
            overlay.actions = Self.noActions
            overlay.contentsScale = UIScreen.main.scale
            layer.addSublayer(overlay)
        }

        input.canvas = self
        input.cancelsTouchesInView = false
        input.delaysTouchesEnded = false
        input.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.pencil.rawValue),
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
        addGestureRecognizer(input)

        textTap.addTarget(self, action: #selector(handleTextTap(_:)))
        textTap.isEnabled = false
        addGestureRecognizer(textTap)

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))

        configDidChange(from: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        withoutAnimation {
            for sublayer in [highlightContainer, inkContainer, guideLayer, selectionLayer, handleLayer, lassoLayer, cursorLayer] {
                sublayer.frame = bounds
            }
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let passthrough = passthrough, passthrough(point) { return false }
        return super.point(inside: point, with: event)
    }

    // MARK: Configuration

    private func configDidChange(from old: InkToolConfig?) {
        if let old = old, old.mode != config.mode {
            // Tool switched mid-stroke (e.g. squeeze-and-hold to erase): drop the half-finished input.
            if liveLayer != nil || !finishedPieces.isEmpty || strokesBeforeErase != nil || dragMode != .none {
                inputCancelled()
                input.isEnabled = false   // releases the current touch; re-enabled below
            }
            if !selectedIDs.isEmpty { clearSelection() }
        } else if let old = old, config.mode == .ink, old.color != config.color, !selectedIDs.isEmpty {
            // Picking a colour while a shape is selected recolours it, like Notability.
            recolorSelection(config.color)
        }

        input.isEnabled = !isLocked && (config.mode == .ink || config.mode == .eraser || config.mode == .lasso)
        textTap.isEnabled = !isLocked && config.mode == .text
        hideCursor()
    }

    func setRenderScale(_ scale: CGFloat) {
        guard abs(scale - renderScale) > 0.01 else { return }
        renderScale = scale
        withoutAnimation {
            for layer in strokeLayers.values { layer.contentsScale = contentsScale(for: layer) }
            if let live = liveLayer { live.contentsScale = contentsScale(for: live) }
        }
    }

    /// Sharp at high zoom, but huge shapes are capped (~4 megapixels) so memory stays sane.
    private func contentsScale(for layer: CALayer) -> CGFloat {
        let area = max(1, layer.bounds.width * layer.bounds.height)
        return max(1, min(renderScale, sqrt(4_000_000 / area)))
    }

    // MARK: Strokes

    /// Replaces the page's ink, rebuilding only the layers that changed.
    /// `reorder` restores the exact stacking order (needed after undo / redo).
    func setStrokes(_ newStrokes: [InkStroke], reorder: Bool = true) {
        let oldByID = Dictionary(strokes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newLayers: [UUID: CAShapeLayer] = [:]
        newLayers.reserveCapacity(newStrokes.count)

        withoutAnimation {
            for stroke in newStrokes {
                if let layer = strokeLayers[stroke.id] {
                    if oldByID[stroke.id] != stroke {
                        configure(layer, for: stroke)
                    }
                    newLayers[stroke.id] = layer
                } else if newLayers[stroke.id] == nil {
                    let layer = makeStrokeLayer()
                    configure(layer, for: stroke)
                    if !reorder { container(for: stroke.kind).addSublayer(layer) }
                    newLayers[stroke.id] = layer
                }
            }
            for (id, layer) in strokeLayers where newLayers[id] == nil {
                layer.removeFromSuperlayer()
            }
            if reorder {
                highlightContainer.sublayers = newStrokes.filter { $0.kind == .highlighter }.compactMap { newLayers[$0.id] }
                inkContainer.sublayers = newStrokes.filter { $0.kind != .highlighter }.compactMap { newLayers[$0.id] }
                for piece in finishedPieces {
                    container(for: piece.stroke.kind).addSublayer(piece.layer)
                }
                if let live = liveLayer, let template = liveTemplate {
                    container(for: template.kind).addSublayer(live)
                }
            }
        }

        strokes = newStrokes
        strokeLayers = newLayers

        let remaining = selectedIDs.filter { newLayers[$0] != nil }
        if remaining != selectedIDs {
            selectedIDs = remaining
            updateSelectionChrome()
            delegate?.inkCanvasSelectionDidChange(self)
        } else if !selectedIDs.isEmpty, dragMode == .none {
            updateSelectionChrome()
        }
    }

    private func container(for kind: InkKind) -> CALayer {
        kind == .highlighter ? highlightContainer : inkContainer
    }

    private func makeStrokeLayer() -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.actions = Self.noActions
        layer.fillRule = .nonZero
        layer.strokeColor = nil
        layer.contentsScale = renderScale
        return layer
    }

    private func configure(_ layer: CAShapeLayer, for stroke: InkStroke) {
        layer.setAffineTransform(.identity)
        layer.fillColor = stroke.uiColor.cgColor
        setPath(InkGeometry.path(for: stroke), on: layer)
        layer.contentsScale = contentsScale(for: layer)
    }

    /// Each layer is sized to its own stroke so the render cost stays small.
    private func setPath(_ path: CGPath, on layer: CAShapeLayer) {
        let box = path.boundingBoxOfPath
        guard !box.isNull, !box.isInfinite, box.width.isFinite, box.height.isFinite else {
            layer.path = nil
            return
        }
        let frame = box.insetBy(dx: -2, dy: -2).integral
        var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        layer.frame = frame
        layer.path = path.copy(using: &shift)
    }

    private func withoutAnimation(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    // MARK: Input entry points

    /// Fingers draw only with finger drawing on; otherwise they may still grab a selection or handle.
    func acceptsFingerTouch(at point: CGPoint) -> Bool {
        let drawingMode = config.mode == .ink || config.mode == .eraser || config.mode == .lasso
        if config.fingerDrawing && drawingMode { return true }
        updateZoom()
        return selectionHit(at: point) != nil
    }

    func shouldBeginInput() -> Bool {
        delegate?.inkCanvasShouldBeginInput(self) ?? true
    }

    func inputBegan(_ touch: UITouch, event: UIEvent) {
        updateZoom()
        let point = touch.preciseLocation(in: self)
        let grabbing = (config.mode == .ink || config.mode == .lasso) && selectionHit(at: point) != nil
        touchDismissedSelection = delegate?.inkCanvasDidBeginInput(self, grabbingSelection: grabbing) ?? false
        switch config.mode {
        case .ink: beginInk(touch, event: event)
        case .eraser: beginErase(at: point)
        case .lasso: beginLasso(at: point)
        case .text, .none: break
        }
    }

    func inputMoved(_ touch: UITouch, event: UIEvent) {
        if dragMode != .none {
            moveSelection(to: touch.preciseLocation(in: self))
            return
        }
        switch config.mode {
        case .ink: moveInk(touch, event: event)
        case .eraser: moveErase(touch, event: event)
        case .lasso: moveLasso(to: touch.preciseLocation(in: self))
        case .text, .none: break
        }
    }

    func inputEnded(_ touch: UITouch, event: UIEvent) {
        defer {
            delegate?.inkCanvasDidEndInput(self, cancelled: false)
            if isLocked { DispatchQueue.main.async { [weak self] in self?.applyLock() } }
        }
        if dragMode != .none {
            moveSelection(to: touch.preciseLocation(in: self))
            endSelectionDrag()
            return
        }
        switch config.mode {
        case .ink: endInk(touch, event: event)
        case .eraser:
            moveErase(touch, event: event)
            endErase()
        case .lasso: endLasso(at: touch.preciseLocation(in: self))
        case .text, .none: break
        }
    }

    func inputCancelled() {
        clearAlignment()
        holdWork?.cancel()
        withoutAnimation {
            liveLayer?.removeFromSuperlayer()
            for piece in finishedPieces { piece.layer.removeFromSuperlayer() }
        }
        liveLayer = nil
        liveTemplate = nil
        livePoints = []
        finishedPieces = []
        if strokesBeforeErase != nil { endErase() }
        let wasMoving = dragMode == .move && !isFollowing
        endGhost()
        if dragMode != .none {
            if let before = strokesBeforeDrag, before != strokes { setStrokes(before) }
            lineEdit = lineEditBeforeDrag ?? lineEdit
            applyDrag(.identity)
            dragMode = .none
            strokesBeforeDrag = nil
            lineEditBeforeDrag = nil
            updateSelectionChrome()
        }
        if wasMoving {
            delegate?.inkCanvas(self, movingSelection: .cancelled, by: .zero, at: .zero)
        }
        lassoPoints = []
        withoutAnimation { lassoLayer.path = nil }
        hideCursor()
        isCarrying = false
        delegate?.inkCanvasDidEndInput(self, cancelled: true)
    }

    private func updateZoom() {
        let a = convert(CGPoint.zero, to: nil)
        let b = convert(CGPoint(x: 100, y: 0), to: nil)
        zoom = max(0.05, hypot(b.x - a.x, b.y - a.y) / 100)
    }

    private func rawPressure(_ touch: UITouch) -> Float {
        guard config.pressure, touch.type == .pencil, touch.maximumPossibleForce > 0 else { return 0.5 }
        let force = min(1, max(0, touch.force / touch.maximumPossibleForce))
        // Gentle curve: normal handwriting lands near the nominal width.
        return Float(pow(force, 0.65))
    }

    // MARK: Ink

    private func beginInk(_ touch: UITouch, event: UIEvent) {
        let location = touch.preciseLocation(in: self)
        let hadSelection = !selectedIDs.isEmpty
        if beginSelectionDrag(at: location) { return }
        if hadSelection { touchDismissedSelection = true }

        holdWork?.cancel()
        didSnapShape = false
        didCarry = false
        snappedLineStart = nil
        finishedPieces = []
        lastSample = nil
        lastSampleInside = true
        smoothedPressure = rawPressure(touch)
        liveTemplate = InkStroke(
            id: UUID(),
            kind: config.kind,
            style: config.style,
            color: config.color,
            width: config.width,
            points: [],
            time: Date().timeIntervalSinceReferenceDate
        )
        startPiece()

        appendSamples(from: touch, event: event)
        holdAnchor = location
        scheduleHold()
        renderLive(predicted: [])
    }

    private func moveInk(_ touch: UITouch, event: UIEvent) {
        guard liveTemplate != nil else { return }
        let location = touch.preciseLocation(in: self)

        if didSnapShape {
            adjustHeldShape(at: location)
            return
        }

        appendSamples(from: touch, event: event)
        if InkGeometry.distance(location, holdAnchor) > 3 / zoom {
            holdAnchor = location
            scheduleHold()
        }

        var predicted: [InkPoint] = []
        if config.prediction, liveLayer != nil, let predictions = event.predictedTouches(for: touch) {
            predicted = predictions
                .map { $0.preciseLocation(in: self) }
                .filter { bounds.contains($0) }
                .map { InkPoint($0, pressure: smoothedPressure) }
        }
        renderLive(predicted: predicted)
    }

    private func endInk(_ touch: UITouch, event: UIEvent) {
        holdWork?.cancel()
        guard liveTemplate != nil else { return }
        if didSnapShape {
            adjustHeldShape(at: touch.preciseLocation(in: self))
            clearAlignment()
        } else {
            appendSamples(from: touch, event: event)
        }
        finishPiece()
        // Written across the page border: its pieces here and on the other pages are one stroke.
        let link = didCarry ? liveTemplate?.id : nil
        let pieces = finishedPieces.map { piece -> (stroke: InkStroke, layer: CAShapeLayer) in
            var stroke = piece.stroke
            stroke.link = link ?? stroke.link
            return (stroke, piece.layer)
        }
        finishedPieces = []
        liveTemplate = nil
        guard !pieces.isEmpty else { return }

        // Tapping somewhere else just lets go of the selection, like Notability: no dot.
        if touchDismissedSelection, !didSnapShape, isTap(pieces.map { $0.stroke }) {
            withoutAnimation {
                for piece in pieces { piece.layer.removeFromSuperlayer() }
            }
            return
        }

        let previous = strokes
        for piece in pieces {
            strokes.append(piece.stroke)
            strokeLayers[piece.stroke.id] = piece.layer
        }
        delegate?.inkCanvas(self, didCommit: strokes, replacing: previous, actionName: didSnapShape ? "Shape" : "Ink")

        // A snapped shape stays selected so it can be adjusted straight away.
        if didSnapShape, pieces.count == 1, let shape = pieces.first?.stroke {
            selectedIDs = [shape.id]
            updateSelectionChrome()
            delegate?.inkCanvasSelectionDidChange(self)
        }
    }

    /// The Pencil came down and lifted without really moving.
    private func isTap(_ pieces: [InkStroke]) -> Bool {
        let points = pieces.flatMap { $0.points.map { $0.location } }
        guard let first = points.first else { return true }
        let slop = 4 / zoom
        return points.allSatisfy { InkGeometry.distance($0, first) <= slop }
    }

    private func startPiece() {
        guard var template = liveTemplate else { return }
        if !finishedPieces.isEmpty {
            // Re-entering the page: this piece starts now.
            template.time = Date().timeIntervalSinceReferenceDate
            liveTemplate = template
        }
        livePoints = []
        let layer = makeStrokeLayer()
        layer.fillColor = template.uiColor.cgColor
        withoutAnimation { container(for: template.kind).addSublayer(layer) }
        liveLayer = layer
    }

    private func finishPiece() {
        guard let layer = liveLayer, var stroke = liveTemplate else { return }
        liveLayer = nil
        guard !livePoints.isEmpty else {
            withoutAnimation { layer.removeFromSuperlayer() }
            return
        }
        stroke.id = UUID()
        stroke.points = livePoints
        stroke.duration = Float(max(0, Date().timeIntervalSinceReferenceDate - stroke.time))
        livePoints = []
        withoutAnimation { setPath(InkGeometry.path(for: stroke), on: layer) }
        finishedPieces.append((stroke: stroke, layer: layer))
    }

    /// Adds Pencil samples, cutting the stroke exactly at the page edge.
    private func appendSamples(from touch: UITouch, event: UIEvent) {
        let samples = event.coalescedTouches(for: touch) ?? [touch]
        for sample in samples {
            let point = sample.preciseLocation(in: self)
            let pressure = rawPressure(sample)
            if lastSample == nil {
                smoothedPressure = pressure
            } else {
                smoothedPressure += (pressure - smoothedPressure) * 0.35
            }

            let inside = bounds.contains(point)
            if inside {
                if !lastSampleInside, let previous = lastSample {
                    // Back from the neighbouring page: it stops drawing, this page carries on.
                    let edge = edgePoint(inside: point, outside: previous)
                    delegate?.inkCanvas(self, didReturnInkAt: convert(edge, to: nil))
                    if liveLayer == nil { startPiece() }
                    addPoint(edge, force: true)
                } else if liveLayer == nil {
                    startPiece()
                }
                addPoint(point, force: false)
            } else {
                if lastSampleInside, let previous = lastSample, liveLayer != nil {
                    let edge = edgePoint(inside: previous, outside: point)
                    addPoint(edge, force: true)
                    finishPiece()
                    carry(edge)
                }
                // Off this page: the page underneath keeps drawing the stroke.
                carry(point)
            }
            lastSample = point
            lastSampleInside = inside
        }
    }

    private func carry(_ point: CGPoint) {
        guard let template = liveTemplate, !didSnapShape else { return }
        didCarry = true
        delegate?.inkCanvas(self, carryInkTo: convert(point, to: nil), pressure: smoothedPressure, template: template)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    // MARK: Ink written across the page border

    /// Continues a stroke that started on another page and crossed onto this one.
    func carryInk(atWindowPoint windowPoint: CGPoint, pressure: Float, template: InkStroke) {
        guard config.mode == .ink, !isLocked else { return }
        if !isCarrying {
            guard liveTemplate == nil else { return }   // this page is busy with its own stroke
            updateZoom()
            isCarrying = true
            var carried = template
            carried.points = []
            carried.link = template.id   // one stroke with the piece on the page it started on
            carried.time = Date().timeIntervalSinceReferenceDate
            liveTemplate = carried
            finishedPieces = []
        }
        smoothedPressure = pressure
        let entering = liveLayer == nil
        if entering { startPiece() }
        addPoint(clamped(convert(windowPoint, from: nil)), force: entering)
        renderLive(predicted: [])
    }

    /// The stroke moved off this page again (back to where it started, or onto another page).
    func endCarriedPiece(atWindowPoint windowPoint: CGPoint) {
        guard isCarrying, liveLayer != nil else { return }
        addPoint(clamped(convert(windowPoint, from: nil)), force: true)
        renderLive(predicted: [])
        finishPiece()
    }

    /// The Pencil was lifted: keep the part of the stroke that crossed onto this page.
    func finishCarriedInk() {
        guard isCarrying else { return }
        isCarrying = false
        finishPiece()
        let pieces = finishedPieces
        finishedPieces = []
        liveTemplate = nil
        guard !pieces.isEmpty else { return }
        let previous = strokes
        for piece in pieces {
            strokes.append(piece.stroke)
            strokeLayers[piece.stroke.id] = piece.layer
        }
        delegate?.inkCanvas(self, didCommit: strokes, replacing: previous, actionName: "Ink")
    }

    func cancelCarriedInk() {
        guard isCarrying else { return }
        isCarrying = false
        withoutAnimation {
            liveLayer?.removeFromSuperlayer()
            for piece in finishedPieces { piece.layer.removeFromSuperlayer() }
        }
        liveLayer = nil
        liveTemplate = nil
        livePoints = []
        finishedPieces = []
    }

    private func addPoint(_ point: CGPoint, force: Bool) {
        if !force, let last = livePoints.last, InkGeometry.distance(last.location, point) < 0.4 / zoom {
            return
        }
        livePoints.append(InkPoint(point, pressure: smoothedPressure))
    }

    private func edgePoint(inside a: CGPoint, outside b: CGPoint) -> CGPoint {
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0..<14 {
            let mid = (low + high) / 2
            let p = CGPoint(x: a.x + (b.x - a.x) * mid, y: a.y + (b.y - a.y) * mid)
            if bounds.contains(p) { low = mid } else { high = mid }
        }
        return CGPoint(x: a.x + (b.x - a.x) * low, y: a.y + (b.y - a.y) * low)
    }

    private func renderLive(predicted: [InkPoint]) {
        guard let layer = liveLayer, let template = liveTemplate, !livePoints.isEmpty else { return }
        let points = predicted.isEmpty ? livePoints : livePoints + predicted
        let path = InkGeometry.path(points: points, kind: template.kind, style: template.style,
                                    width: template.width, shape: template.shape)
        withoutAnimation { setPath(path, on: layer) }
    }

    // MARK: Draw & hold shapes

    private func scheduleHold() {
        holdWork?.cancel()
        guard config.shapeRecognition, !didSnapShape else { return }
        let work = DispatchWorkItem { [weak self] in self?.snapToShape() }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: work)
    }

    private func snapToShape() {
        guard liveLayer != nil, !didCarry, finishedPieces.isEmpty, !didSnapShape, livePoints.count >= 3,
              let last = livePoints.last?.location,
              let shape = ShapeRecognizer.recognize(livePoints.map { $0.location }, align: config.shapeAlignment,
                                                     zoom: zoom) else { return }
        heldPoint = last
        prepareAlignment()

        let pressure = livePoints.reduce(Float(0)) { $0 + $1.pressure } / Float(livePoints.count)
        let points: [CGPoint]
        if shape.kind == .line, let fitStart = shape.points.first {
            var start = fitStart
            if config.shapeAlignment, let target = alignment.nearest(start, within: 5 / zoom),
               InkGeometry.distance(target, last) > 8, bounds.contains(target) {
                start = target
            }
            points = ShapeRecognizer.densify([start, boundedLineEnd(from: start, towards: last)], closed: false)
        } else {
            points = ShapeRecognizer.outlineInside(shape.points, bounds: bounds)
        }
        livePoints = points.map { InkPoint($0, pressure: pressure) }
        didSnapShape = true
        liveTemplate?.shape = shape.kind
        snappedLineStart = shape.kind == .line ? points.first : nil
        if shape.kind == .outline {
            heldOutline = livePoints
            movingBox = ShapeRecognizer.boundingBox(points)
        }
        renderLive(predicted: [])

        if #available(iOS 17.5, *) {
            UICanvasFeedbackGenerator(view: self).alignmentOccurred(at: points.last ?? holdAnchor)
        }
    }

    private func prepareAlignment() {
        alignment = ShapeAlignment()
        guard config.shapeAlignment else { return }
        alignment.x.append(bounds.midX)
        alignment.y.append(bounds.midY)
        for stroke in strokes where !selectedIDs.contains(stroke.id) && stroke.shape != nil {
            if stroke.shape == .line, let a = stroke.points.first, let b = stroke.points.last {
                alignment.addLine(a.location, b.location)
            } else {
                alignment.addOutline(ShapeRecognizer.boundingBox(stroke.points.map(\.location)))
            }
        }
    }

    private func clearAlignment() {
        guideLayer.path = nil
        movingBox = .null
        heldOutline = []
        alignment = ShapeAlignment()
    }

    private func guidedOffset(_ raw: CGVector) -> CGVector {
        guard config.shapeAlignment, !movingBox.isNull, hypot(raw.dx, raw.dy) > 2 / zoom else {
            guideLayer.path = nil
            return raw
        }
        let match = alignment.aligned(movingBox, by: raw, reach: 3.5 / zoom)
        let path = CGMutablePath()
        if let x = match.guideX {
            path.move(to: CGPoint(x: x, y: bounds.minY))
            path.addLine(to: CGPoint(x: x, y: bounds.maxY))
        }
        if let y = match.guideY {
            path.move(to: CGPoint(x: bounds.minX, y: y))
            path.addLine(to: CGPoint(x: bounds.maxX, y: y))
        }
        guideLayer.lineWidth = 1 / zoom
        guideLayer.path = path
        return match.delta
    }

    private func adjustHeldShape(at point: CGPoint) {
        if let start = snappedLineStart {
            let end = boundedLineEnd(from: start, towards: point)
            guard InkGeometry.distance(start, end) >= 2 / zoom else { return }
            let pressure = livePoints.first?.pressure ?? 0.5
            livePoints = ShapeRecognizer.densify([start, end], closed: false).map { InkPoint($0, pressure: pressure) }
        } else if !heldOutline.isEmpty {
            var delta = guidedOffset(CGVector(dx: point.x - heldPoint.x, dy: point.y - heldPoint.y))
            delta.dx = max(bounds.minX - movingBox.minX, min(bounds.maxX - movingBox.maxX, delta.dx))
            delta.dy = max(bounds.minY - movingBox.minY, min(bounds.maxY - movingBox.maxY, delta.dy))
            livePoints = heldOutline.map { sample in
                let p = sample.location
                return InkPoint(CGPoint(x: p.x + delta.dx, y: p.y + delta.dy), pressure: sample.pressure)
            }
        }
        renderLive(predicted: [])
    }

    private func boundedLineEnd(from start: CGPoint, towards point: CGPoint, adjusting: Bool = false) -> CGPoint {
        let target = CGPoint(x: min(bounds.maxX, max(bounds.minX, point.x)),
                             y: min(bounds.maxY, max(bounds.minY, point.y)))
        guard config.shapeAlignment else { return target }
        guideLayer.path = nil
        if let joint = alignment.nearest(target, within: (adjusting ? 4 : 7) / zoom),
           bounds.contains(joint), InkGeometry.distance(start, joint) > 4 / zoom {
            let r = 6 / zoom
            guideLayer.lineWidth = 1.5 / zoom
            guideLayer.path = CGPath(ellipseIn: CGRect(x: joint.x - r, y: joint.y - r,
                                                       width: r * 2, height: r * 2), transform: nil)
            return joint
        }
        let end = ShapeRecognizer.snappedLineEnd(from: start, to: target, zoom: zoom, adjusting: adjusting)
        // Keep the snapped bearing if the angle adjustment puts the endpoint off-page.
        let dx = end.x - start.x, dy = end.y - start.y
        let horizontal = dx == 0 ? 1 : ((dx > 0 ? bounds.maxX : bounds.minX) - start.x) / dx
        let vertical = dy == 0 ? 1 : ((dy > 0 ? bounds.maxY : bounds.minY) - start.y) / dy
        let fraction = max(0, min(1, horizontal, vertical))
        return CGPoint(x: start.x + fraction * dx, y: start.y + fraction * dy)
    }

    // MARK: Eraser

    private var eraserRadius: CGFloat { config.eraserSize / zoom }

    private func beginErase(at point: CGPoint) {
        strokesBeforeErase = strokes
        erasedLinks = []
        lastErasePoint = point
        showCursor(at: point)
        erase(at: point)
    }

    private func moveErase(_ touch: UITouch, event: UIEvent) {
        let samples = event.coalescedTouches(for: touch) ?? [touch]
        for sample in samples {
            let point = sample.preciseLocation(in: self)
            let start = lastErasePoint ?? point
            let gap = InkGeometry.distance(start, point)
            let steps = max(1, Int(gap / max(eraserRadius * 0.5, 0.5)))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                let p = CGPoint(x: start.x + (point.x - start.x) * t, y: start.y + (point.y - start.y) * t)
                if bounds.insetBy(dx: -eraserRadius, dy: -eraserRadius).contains(p) {
                    erase(at: p)
                }
                if !bounds.contains(p) {
                    // The eraser keeps working when it crosses onto the next / previous page.
                    delegate?.inkCanvas(self, eraseAtWindowPoint: convert(p, to: nil))
                }
            }
            lastErasePoint = point
        }
        let location = touch.preciseLocation(in: self)
        if bounds.contains(location) {
            showCursor(at: location)
        } else {
            hideCursor()
        }
    }

    /// Erasing that started on a neighbouring page and crossed onto this one.
    func eraseFromNeighbour(at point: CGPoint) {
        guard config.mode == .eraser, !isLocked else { return }
        if strokesBeforeErase == nil {
            updateZoom()
            strokesBeforeErase = strokes
            erasedLinks = []
        }
        showCursor(at: point)
        erase(at: point)
    }

    func finishNeighbourErase() {
        guard strokesBeforeErase != nil else { return }
        endErase(notifyNeighbours: false)
    }

    private func erase(at center: CGPoint) {
        let radius = eraserRadius
        var changed = false
        var erasing = Set<UUID>()
        var result: [InkStroke] = []
        result.reserveCapacity(strokes.count)

        for stroke in strokes {
            guard let frame = strokeLayers[stroke.id]?.frame,
                  frame.insetBy(dx: -radius, dy: -radius).contains(center) else {
                result.append(stroke)
                continue
            }
            if config.partialEraser {
                if let pieces = InkGeometry.erase(stroke, center: center, radius: radius) {
                    result.append(contentsOf: pieces)
                    changed = true
                } else {
                    result.append(stroke)
                }
            } else if InkGeometry.intersects(stroke, center: center, radius: radius) {
                changed = true
                if let link = stroke.link { erasing.insert(link) }
            } else {
                result.append(stroke)
            }
        }

        // A stroke written across the page border goes whole: its other pieces too.
        if !erasing.isEmpty {
            result.removeAll { $0.link.map(erasing.contains) ?? false }
        }
        if changed { setStrokes(result, reorder: false) }
        let newLinks = erasing.subtracting(erasedLinks)
        if !newLinks.isEmpty {
            erasedLinks.formUnion(newLinks)
            delegate?.inkCanvas(self, didEraseLinked: newLinks)
        }
    }

    /// The rest of these strokes (written across the page border) were erased on another page:
    /// their pieces here go too, kept with that eraser stroke (`finishNeighbourErase`).
    /// Returns false if this page has none of them.
    func eraseLinked(_ links: Set<UUID>) -> Bool {
        guard !isLocked else { return false }
        let kept = strokes.filter { stroke in stroke.link.map { !links.contains($0) } ?? true }
        guard kept.count != strokes.count else { return false }
        if strokesBeforeErase == nil { strokesBeforeErase = strokes }
        erasedLinks.formUnion(links)
        selectedIDs.formIntersection(Set(kept.map { $0.id }))
        setStrokes(kept, reorder: false)
        return true
    }

    private func endErase(notifyNeighbours: Bool = true) {
        hideCursor()
        lastErasePoint = nil
        erasedLinks = []
        if notifyNeighbours {
            delegate?.inkCanvasDidFinishErasing(self)
        }
        guard let before = strokesBeforeErase else { return }
        strokesBeforeErase = nil
        if before != strokes {
            delegate?.inkCanvas(self, didCommit: strokes, replacing: before, actionName: "Erase")
        }
    }

    // MARK: Cursor (eraser circle / hover preview)

    private func showCursor(at point: CGPoint) {
        let radius: CGFloat
        if config.mode == .eraser {
            radius = eraserRadius
            cursorLayer.fillColor = UIColor(white: 0.5, alpha: 0.12).cgColor
            cursorLayer.strokeColor = UIColor(white: 0.25, alpha: 0.8).cgColor
        } else {
            radius = max(1, CGFloat(config.width) / 2)
            let color = InkColor.uiColor(config.color)
            cursorLayer.fillColor = color.withAlphaComponent(0.35).cgColor
            cursorLayer.strokeColor = color.withAlphaComponent(0.8).cgColor
        }
        withoutAnimation {
            cursorLayer.lineWidth = 1 / zoom
            cursorLayer.path = CGPath(
                ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2),
                transform: nil
            )
            cursorLayer.isHidden = false
        }
    }

    private func hideCursor() {
        withoutAnimation { cursorLayer.isHidden = true }
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            let point = gesture.location(in: self)
            lastHoverPoint = point
            if hoverMoving || hoverMovePending { hideCursor(); return }
            guard config.mode == .eraser || config.mode == .ink, liveLayer == nil, strokesBeforeErase == nil else {
                hideCursor()
                return
            }
            updateZoom()
            showCursor(at: gesture.location(in: self))
        default:
            lastHoverPoint = nil
            if strokesBeforeErase == nil { hideCursor() }
        }
    }

    /// After squeezing a selected shape, hover carries its copy until the Pencil touches down
    /// or leaves hover range. The existing selection move path handles undo and page boundaries.
    func startHoverMove(at pencilPoint: CGPoint?) {
        guard !selectedIDs.isEmpty else { return }
        finishHoverMove()
        hoverMovePending = true
        if let point = pencilPoint ?? lastHoverPoint {
            hoverMovePending = false
            hoverMoving = beginSelectionDrag(at: point, forceMove: true)
        }
    }

    func updateHoverMove(at point: CGPoint) {
        if hoverMovePending {
            hoverMovePending = false
            hoverMoving = beginSelectionDrag(at: point, forceMove: true)
        }
        if hoverMoving { moveSelection(to: point) }
    }

    func finishHoverMove() {
        hoverMovePending = false
        if hoverMoving {
            hoverMoving = false
            endSelectionDrag()
        }
    }

    // MARK: Text

    @objc private func handleTextTap(_ gesture: UITapGestureRecognizer) {
        delegate?.inkCanvas(self, didRequestTextAt: gesture.location(in: self))
    }

    // MARK: Selection (lasso selections and freshly snapped shapes)

    private var handleRadius: CGFloat { 9 / zoom }

    private enum SelectionHit {
        case lineStart, lineEnd, scale(Int), move
    }

    private func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    private func selectionHit(at point: CGPoint) -> SelectionHit? {
        guard !selectedIDs.isEmpty else { return nil }
        let grab = handleRadius * 2.6
        if let line = lineEdit {
            let startDistance = InkGeometry.distance(point, line.start)
            let endDistance = InkGeometry.distance(point, line.end)
            let endpointReach = min(grab, InkGeometry.distance(line.start, line.end) * 0.34)
            if min(startDistance, endDistance) <= endpointReach { return startDistance <= endDistance ? .lineStart : .lineEnd }
            let width = CGFloat(strokes.first { $0.id == line.id }?.width ?? 2)
            if InkGeometry.distance(from: point, toSegment: line.start, line.end) <= max(14 / zoom, width) {
                return .move
            }
            return nil
        }
        guard !selectionRect.isNull else { return nil }
        let handles = corners(of: selectionRect)
        let available = isOutlineSelected ? Array(handles.indices) : [2]
        let reach = isOutlineSelected ? min(grab, max(selectionRect.width, selectionRect.height) * 0.34) : grab
        if let closest = available.min(by: { InkGeometry.distance(point, handles[$0]) < InkGeometry.distance(point, handles[$1]) }),
           InkGeometry.distance(point, handles[closest]) <= reach { return .scale(closest) }
        if selectionRect.insetBy(dx: -12 / zoom, dy: -12 / zoom).contains(point) { return .move }
        return nil
    }

    /// True if a touch here would grab the selection (to move it or drag a handle).
    func hitsSelection(at point: CGPoint) -> Bool {
        updateZoom()
        return selectionHit(at: point) != nil
    }

    /// Starts moving / resizing the selection if the touch grabbed it; otherwise clears it.
    private func beginSelectionDrag(at point: CGPoint, forceMove: Bool = false) -> Bool {
        guard let hit: SelectionHit = forceMove && !selectedIDs.isEmpty ? .move : selectionHit(at: point) else {
            if !selectedIDs.isEmpty { clearSelection() }
            return false
        }
        dragStart = point
        dragTransform = .identity
        dragOrigins = [:]
        strokesBeforeDrag = strokes
        lineEditBeforeDrag = lineEdit
        if lineEdit != nil || isOutlineSelected {
            prepareAlignment()
            if let stroke = strokes.first(where: { selectedIDs.contains($0.id) }) {
                movingBox = ShapeRecognizer.boundingBox(stroke.points.map(\.location))
            }
        }
        switch hit {
        case .lineStart: dragMode = .lineStart
        case .lineEnd: dragMode = .lineEnd
        case .scale(let corner):
            scaleCorner = corner
            dragMode = .scale
        case .move: dragMode = .move
        }
        if dragMode == .move || dragMode == .scale {
            for id in selectedIDs {
                if let layer = strokeLayers[id] { dragOrigins[id] = layer.position }
            }
        }
        if dragMode == .move {
            startGhost()
            delegate?.inkCanvas(self, movingSelection: .began, by: .zero, at: convert(point, to: nil))
        }
        return true
    }

    /// While a selection is moved, a picture of it floats above every page (the page itself
    /// clips at its edge), so it can be dragged onto the next or previous page.
    private func startGhost() {
        let selected = strokes.filter { selectedIDs.contains($0.id) }
        var rect = CGRect.null
        for stroke in selected {
            if let frame = strokeLayers[stroke.id]?.frame { rect = rect.union(frame) }
        }
        guard !rect.isNull, rect.width > 0 || rect.height > 0 else { return }
        rect = rect.insetBy(dx: -6 / zoom, dy: -6 / zoom)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = min(4, max(1, UIScreen.main.scale * zoom))
        let boxColor = UIColor(cgColor: selectionLayer.strokeColor ?? UIColor.systemBlue.cgColor)
        let drawBox = lineEdit == nil
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let cg = context.cgContext
            for stroke in selected {
                guard let layer = strokeLayers[stroke.id] else { continue }
                cg.saveGState()
                cg.translateBy(x: layer.frame.minX - rect.minX, y: layer.frame.minY - rect.minY)
                layer.render(in: cg)
                cg.restoreGState()
            }
            if drawBox {
                let box = UIBezierPath(roundedRect: CGRect(origin: .zero, size: rect.size).insetBy(dx: 1 / zoom, dy: 1 / zoom),
                                       cornerRadius: 6 / zoom)
                box.lineWidth = 1.4 / zoom
                box.setLineDash([6 / zoom, 4 / zoom], count: 2, phase: 0)
                boxColor.setStroke()
                box.stroke()
            }
        }

        ghostRect = rect
        withoutAnimation {
            for stroke in selected { strokeLayers[stroke.id]?.isHidden = true }
            selectionLayer.isHidden = true
            handleLayer.isHidden = true
        }
        delegate?.inkCanvas(self, dragGhost: image, windowFrame: convert(rect, to: nil))
    }

    private func endGhost() {
        guard !ghostRect.isNull else { return }
        ghostRect = .null
        withoutAnimation {
            for layer in strokeLayers.values where layer.isHidden { layer.isHidden = false }
            selectionLayer.isHidden = false
            handleLayer.isHidden = false
        }
        delegate?.inkCanvas(self, dragGhost: nil, windowFrame: nil)
    }

    /// Let go with the selection's centre on another page: that page takes it.
    private func handOverIfDroppedOffPage(moved: [InkStroke], previous: [InkStroke]) -> Bool {
        let selected = moved.filter { selectedIDs.contains($0.id) }
        let box = selected.reduce(CGRect.null) { $0.union(InkGeometry.pointBounds($1)) }
        guard !box.isNull, let delegate = delegate else { return false }
        let center = CGPoint(x: box.midX, y: box.midY)
        guard !bounds.contains(center),
              delegate.inkCanvas(self, handOver: selected, droppedAt: convert(center, to: nil)) else { return false }
        let remaining = previous.filter { !selectedIDs.contains($0.id) }
        selectedIDs = []
        lineEdit = nil
        setStrokes(remaining, reorder: false)
        updateSelectionChrome()
        delegate.inkCanvasSelectionDidChange(self)
        delegate.inkCanvas(self, didCommit: remaining, replacing: previous, actionName: "Move to Page")
        return true
    }

    /// Adds strokes that were just moved here from another page to the selection.
    func select(_ ids: Set<UUID>) {
        updateZoom()
        selectedIDs.formUnion(ids.intersection(Set(strokes.map { $0.id })))
        lineEdit = nil
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
    }

    /// Another page's part of the same selection is being moved: this page's part moves with it
    /// (by the same page points) and is put down with it.
    func followSelectionMove(_ phase: SelectionMovePhase, by offset: CGVector) {
        switch phase {
        case .began:
            guard !selectedIDs.isEmpty, dragMode == .none else { return }
            updateZoom()
            isFollowing = true
            dragStart = .zero
            dragTransform = .identity
            dragOrigins = [:]
            strokesBeforeDrag = strokes
            lineEditBeforeDrag = lineEdit
            dragMode = .move
            for id in selectedIDs {
                if let layer = strokeLayers[id] { dragOrigins[id] = layer.position }
            }
            startGhost()
        case .moved:
            guard isFollowing else { return }
            applyDrag(CGAffineTransform(translationX: offset.dx, y: offset.dy))
        case .ending, .ended:
            guard isFollowing else { return }
            isFollowing = false
            commitDrag()
            strokesBeforeDrag = nil
            lineEditBeforeDrag = nil
        case .cancelled:
            guard isFollowing else { return }
            isFollowing = false
            endGhost()
            if let before = strokesBeforeDrag, before != strokes { setStrokes(before) }
            lineEdit = lineEditBeforeDrag ?? lineEdit
            applyDrag(.identity)
            dragMode = .none
            strokesBeforeDrag = nil
            lineEditBeforeDrag = nil
            updateSelectionChrome()
        }
    }

    /// The pages scrolled under a finger holding the selection still: the selection keeps up.
    func continueSelectionMove(atWindowPoint point: CGPoint) {
        guard dragMode == .move, !isFollowing else { return }
        moveSelection(to: convert(point, from: nil))
    }

    private func moveSelection(to point: CGPoint) {
        // A tap on an endpoint must not re-snap a previously adjusted line.
        if dragTransform.isIdentity, lineEdit?.start == lineEditBeforeDrag?.start, lineEdit?.end == lineEditBeforeDrag?.end,
           InkGeometry.distance(point, dragStart) < 0.6 / zoom { return }
        switch dragMode {
        case .move:
            let offset = guidedOffset(CGVector(dx: point.x - dragStart.x, dy: point.y - dragStart.y))
            applyDrag(CGAffineTransform(translationX: offset.dx, y: offset.dy))
            if !isFollowing {
                delegate?.inkCanvas(self, movingSelection: .moved, by: offset, at: convert(point, to: nil))
            }
        case .scale:
            let handles = corners(of: selectionRect)
            let handle = handles[scaleCorner]
            let anchor = handles[(scaleCorner + 2) % 4]
            let original = CGVector(dx: handle.x - anchor.x, dy: handle.y - anchor.y)
            let current = CGVector(dx: original.dx + point.x - dragStart.x, dy: original.dy + point.y - dragStart.y)
            let denominator = original.dx * original.dx + original.dy * original.dy
            guard denominator > 0 else { return }
            let scale = max(0.1, (current.dx * original.dx + current.dy * original.dy) / denominator)
            applyDrag(CGAffineTransform(translationX: anchor.x, y: anchor.y)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -anchor.x, y: -anchor.y))
        case .lineStart, .lineEnd:
            guard var line = lineEditBeforeDrag,
                  let index = strokes.firstIndex(where: { $0.id == line.id }),
                  let layer = strokeLayers[line.id] else { return }
            let movingStart = dragMode == .lineStart
            let original = movingStart ? line.start : line.end
            let fixed = movingStart ? line.end : line.start
            let target = CGPoint(x: original.x + point.x - dragStart.x, y: original.y + point.y - dragStart.y)
            let end = boundedLineEnd(from: fixed, towards: target, adjusting: true)
            guard InkGeometry.distance(fixed, end) >= min(6 / zoom, InkGeometry.distance(line.start, line.end)) else { return }
            if movingStart { line.start = end } else { line.end = end }
            lineEdit = line
            var stroke = strokes[index]
            stroke.shape = .line
            let pressure = stroke.points.first?.pressure ?? 0.5
            stroke.points = ShapeRecognizer.densify([line.start, line.end], closed: false).map { InkPoint($0, pressure: pressure) }
            strokes[index] = stroke
            withoutAnimation {
                configure(layer, for: stroke)
                drawLineHandles()
            }
        case .none:
            break
        }
    }

    private func endSelectionDrag() {
        defer { clearAlignment() }
        switch dragMode {
        case .move:
            // Its parts on other pages are put down too, in the same Undo.
            let offset = CGVector(dx: dragTransform.tx, dy: dragTransform.ty)
            delegate?.inkCanvas(self, movingSelection: .ending, by: offset, at: .zero)
            commitDrag()
            delegate?.inkCanvas(self, movingSelection: .ended, by: offset, at: .zero)
        case .scale:
            commitDrag()
        case .lineStart, .lineEnd:
            dragMode = .none
            if let before = strokesBeforeDrag, before != strokes {
                delegate?.inkCanvas(self, didCommit: strokes, replacing: before, actionName: "Adjust Line")
            }
        case .none:
            break
        }
        strokesBeforeDrag = nil
        lineEditBeforeDrag = nil
    }

    private func applyDrag(_ transform: CGAffineTransform) {
        dragTransform = transform
        let linear = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
        withoutAnimation {
            for id in selectedIDs {
                guard let layer = strokeLayers[id], let origin = dragOrigins[id] else { continue }
                layer.position = origin.applying(transform)
                layer.setAffineTransform(linear)
            }
            if let line = lineEdit {
                drawLineHandles(start: line.start.applying(transform), end: line.end.applying(transform))
            } else {
                drawSelectionBox(selectionRect.applying(transform))
            }
        }
        if !ghostRect.isNull {
            delegate?.inkCanvas(self, dragGhost: nil, windowFrame: convert(ghostRect.applying(transform), to: nil))
        }
    }

    private func commitDrag() {
        let transform = dragTransform
        let wasMove = dragMode == .move
        dragMode = .none
        dragOrigins = [:]
        endGhost()
        guard transform != .identity else {
            updateSelectionChrome()
            return
        }
        let scale = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
        let previous = strokesBeforeDrag ?? strokes
        let moved = strokes.map { selectedIDs.contains($0.id) ? $0.transformed(by: transform, widthScale: scale) : $0 }
        if wasMove, handOverIfDroppedOffPage(moved: moved, previous: previous) { return }
        setStrokes(moved, reorder: false)
        updateSelectionChrome()
        delegate?.inkCanvas(self, didCommit: moved, replacing: previous, actionName: wasMove ? "Move" : "Resize")
    }

    // MARK: Lasso

    private func beginLasso(at point: CGPoint) {
        if !selectedIDs.isEmpty, selectionHit(at: point) == nil { touchDismissedSelection = true }
        if beginSelectionDrag(at: point) { return }
        lassoPoints = [point]
        updateLassoLayer()
    }

    private func moveLasso(to point: CGPoint) {
        if let last = lassoPoints.last, InkGeometry.distance(last, point) < 1.5 / zoom { return }
        lassoPoints.append(point)
        updateLassoLayer()
    }

    private func endLasso(at point: CGPoint) {
        defer {
            lassoPoints = []
            withoutAnimation { lassoLayer.path = nil }
        }
        if let start = lassoPoints.first, InkGeometry.distance(start, point) <= 5 / zoom,
           lassoPoints.allSatisfy({ InkGeometry.distance(start, $0) <= 5 / zoom }) {
            delegate?.inkCanvas(self, didTapSelectAt: point, allowPaste: !touchDismissedSelection)
            return
        }
        guard lassoPoints.count > 2 else { return }

        selectedIDs = caught(by: lassoPoints)
        lineEdit = nil
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
        // The lasso can reach over the page border: the pages it covers select what it catches.
        delegate?.inkCanvas(self, didCloseLassoAt: lassoPoints.map { convert($0, to: nil) })
    }

    /// Select the topmost shape near its ink, even after reopening the page.
    func selectShape(at point: CGPoint) -> Bool {
        guard !isLocked else { return false }
        updateZoom()
        let reach = 13 / zoom
        let ordered = strokes.filter { $0.kind == .highlighter } + strokes.filter { $0.kind != .highlighter }
        for stroke in ordered.reversed() {
            guard let frame = strokeLayers[stroke.id]?.frame,
                  frame.insetBy(dx: -reach, dy: -reach).contains(point),
                  InkGeometry.intersects(stroke, center: point, radius: reach),
                  stroke.editableShape != nil else { continue }
            selectedIDs = [stroke.id]
            updateSelectionChrome()
            delegate?.inkCanvasSelectionDidChange(self)
            return true
        }
        return false
    }

    /// The strokes a lasso (page points) catches. Like Notability: catching any part of a stroke
    /// or shape selects all of it.
    private func caught(by points: [CGPoint]) -> Set<UUID> {
        let polygon = CGMutablePath()
        polygon.addLines(between: points)
        polygon.closeSubpath()
        let lassoBox = polygon.boundingBoxOfPath
        var selection = Set<UUID>()
        for stroke in strokes {
            guard let frame = strokeLayers[stroke.id]?.frame, frame.intersects(lassoBox) else { continue }
            if Self.lasso(polygon, catches: stroke) {
                selection.insert(stroke.id)
            }
        }
        return selection
    }

    /// A lasso drawn on another page reached over onto this one (window coordinates).
    func selectCaught(byWindowPolygon points: [CGPoint]) {
        guard !isLocked else { return }
        updateZoom()
        let selection = caught(by: points.map { convert($0, from: nil) })
        guard !selection.isEmpty else { return }
        selectedIDs = selection
        lineEdit = nil
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
    }

    /// The links of selected strokes written across pages.
    var selectedLinks: Set<UUID> {
        Set(strokes.filter { selectedIDs.contains($0.id) }.compactMap { $0.link })
    }

    /// Selects this page's pieces of strokes written across pages.
    func selectLinked(_ links: Set<UUID>) {
        guard !isLocked else { return }
        let ids = Set(strokes.filter { $0.link.map(links.contains) ?? false }.map { $0.id })
        guard !ids.isEmpty, !ids.isSubset(of: selectedIDs) else { return }
        updateZoom()
        selectedIDs.formUnion(ids)
        lineEdit = nil
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
    }

    /// Whether any part of the stroke is inside the lasso: one of its points, or a spot along a
    /// long straight piece (a ruler line has only its two ends).
    private static func lasso(_ polygon: CGPath, catches stroke: InkStroke) -> Bool {
        var previous: CGPoint?
        for point in stroke.points {
            let p = point.location
            if polygon.contains(p) { return true }
            if let a = previous {
                let steps = min(Int(InkGeometry.distance(a, p) / 4), 400)
                if steps > 1 {
                    for i in 1..<steps {
                        let t = CGFloat(i) / CGFloat(steps)
                        if polygon.contains(CGPoint(x: a.x + (p.x - a.x) * t, y: a.y + (p.y - a.y) * t)) { return true }
                    }
                }
            }
            previous = p
        }
        return false
    }

    private func updateLassoLayer() {
        let path = CGMutablePath()
        if lassoPoints.count > 1 { path.addLines(between: lassoPoints) }
        withoutAnimation {
            lassoLayer.lineWidth = 1.4 / zoom
            lassoLayer.lineDashPattern = [NSNumber(value: Double(5 / zoom)), NSNumber(value: Double(4 / zoom))]
            lassoLayer.path = path
        }
    }

    // MARK: Selection chrome

    private func updateSelectionChrome() {
        lineEdit = nil
        isOutlineSelected = false
        if selectedIDs.count == 1, let stroke = strokes.first(where: { selectedIDs.contains($0.id) }) {
            switch stroke.editableShape {
            case .line:
                if let start = stroke.points.first?.location, let end = stroke.points.last?.location {
                    lineEdit = LineEdit(id: stroke.id, start: start, end: end)
                }
            case .outline: isOutlineSelected = true
            case nil: break
            }
        }
        guard !selectedIDs.isEmpty else {
            selectionRect = .null
            withoutAnimation {
                selectionLayer.path = nil
                handleLayer.path = nil
            }
            return
        }
        var rect = CGRect.null
        for id in selectedIDs {
            if let frame = strokeLayers[id]?.frame { rect = rect.union(frame) }
        }
        selectionRect = rect.insetBy(dx: -4 / zoom, dy: -4 / zoom)
        withoutAnimation {
            if lineEdit != nil {
                drawLineHandles()
            } else {
                drawSelectionBox(selectionRect)
            }
        }
    }

    private func drawSelectionBox(_ rect: CGRect) {
        guard !rect.isNull else { return }
        selectionLayer.lineWidth = 1.4 / zoom
        selectionLayer.lineDashPattern = [NSNumber(value: Double(6 / zoom)), NSNumber(value: Double(4 / zoom))]
        // CoreGraphics traps if the corner radius is larger than half the rect, so clamp it.
        let corner = max(0, min(6 / zoom, rect.width / 2, rect.height / 2))
        selectionLayer.path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        let r = handleRadius
        handleLayer.lineWidth = 2 / zoom
        let handles = CGMutablePath()
        let positions = corners(of: rect)
        for point in isOutlineSelected ? positions : [positions[2]] {
            handles.addEllipse(in: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
        }
        handleLayer.path = handles
    }

    private func drawLineHandles(start: CGPoint? = nil, end: CGPoint? = nil) {
        guard let line = lineEdit else { return }
        let a = start ?? line.start
        let b = end ?? line.end
        let r = handleRadius
        let handles = CGMutablePath()
        handles.addEllipse(in: CGRect(x: a.x - r, y: a.y - r, width: r * 2, height: r * 2))
        handles.addEllipse(in: CGRect(x: b.x - r, y: b.y - r, width: r * 2, height: r * 2))
        selectionLayer.path = nil
        handleLayer.lineWidth = 2 / zoom
        handleLayer.path = handles
    }

    // MARK: Selection actions

    func clearSelection() {
        finishHoverMove()
        guard !selectedIDs.isEmpty || !selectionRect.isNull || lineEdit != nil else { return }
        selectedIDs = []
        lineEdit = nil
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
    }

    func selectionSnapshot() -> (strokes: [InkStroke], bounds: CGRect)? {
        let selected = strokes.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { return nil }
        let bounds = selected.reduce(CGRect.null) { $0.union(InkGeometry.pointBounds($1)) }
        return (selected, bounds)
    }

    func deleteSelection() {
        guard !selectedIDs.isEmpty else { return }
        let previous = strokes
        let remaining = strokes.filter { !selectedIDs.contains($0.id) }
        selectedIDs = []
        lineEdit = nil
        setStrokes(remaining, reorder: false)
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
        delegate?.inkCanvas(self, didCommit: remaining, replacing: previous, actionName: "Delete")
    }

    /// `linkMap` gives copies of strokes written across pages new links, shared with the copies
    /// on the other pages.
    func duplicateSelection(linkMap: inout [UUID: UUID]) {
        guard !selectedIDs.isEmpty else { return }
        let previous = strokes
        let offset = CGAffineTransform(translationX: 24, y: 24)
        var copies: [InkStroke] = []
        for stroke in strokes where selectedIDs.contains(stroke.id) {
            var copy = stroke.transformed(by: offset, newID: true)
            if let link = stroke.link {
                let newLink = linkMap[link] ?? UUID()
                linkMap[link] = newLink
                copy.link = newLink
            }
            copies.append(copy)
        }
        let updated = strokes + copies
        setStrokes(updated, reorder: false)
        selectedIDs = Set(copies.map { $0.id })
        if let line = lineEdit, let copy = copies.first {
            lineEdit = LineEdit(id: copy.id, start: line.start.applying(offset), end: line.end.applying(offset))
        }
        updateSelectionChrome()
        delegate?.inkCanvasSelectionDidChange(self)
        delegate?.inkCanvas(self, didCommit: updated, replacing: previous, actionName: "Duplicate")
    }

    func recolorSelection(_ color: UInt32) {
        guard !selectedIDs.isEmpty else { return }
        let previous = strokes
        let updated = strokes.map { stroke -> InkStroke in
            guard selectedIDs.contains(stroke.id) else { return stroke }
            var copy = stroke
            copy.color = color
            return copy
        }
        guard updated != previous else { return }
        setStrokes(updated, reorder: false)
        delegate?.inkCanvas(self, didCommit: updated, replacing: previous, actionName: "Colour")
    }
}
