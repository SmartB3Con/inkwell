import UIKit

/// A view that lets touches fall through to whatever is behind it unless they land on a subview.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Sits on top of one PDF page: images / text boxes underneath, the vector ink canvas above.
/// Content is always laid out in page points, so ink is resolution independent whatever
/// zoom PDFView applies.
final class PageOverlayView: UIView, UIGestureRecognizerDelegate {
    let pageID: UUID
    let pageSize: CGSize
    let ink: InkCanvasView

    private weak var session: NoteSession?
    private let content = UIView()
    private let objectsLayer = PassthroughView()
    private var objectViews: [UUID: PageObjectView] = [:]
    private var objectsInteractive = false
    private var tapToEdit = false

    // Search matches (under the ink, like a highlighter) and the thin line where pages meet.
    private let searchLayer = CAShapeLayer()
    private let searchCurrentLayer = CAShapeLayer()
    private let separator = CALayer()
    private static let noActions: [String: CAAction] = [
        "path": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()
    ]

    init(pageID: UUID, pageSize: CGSize, session: NoteSession) {
        self.pageID = pageID
        self.pageSize = pageSize
        self.session = session
        self.ink = InkCanvasView(pageID: pageID, frame: CGRect(origin: .zero, size: pageSize))
        super.init(frame: CGRect(origin: .zero, size: pageSize))

        backgroundColor = .clear
        isOpaque = false

        addSubview(content)
        content.addSubview(objectsLayer)
        content.addSubview(ink)

        searchLayer.fillColor = UIColor(red: 1, green: 0.84, blue: 0.1, alpha: 0.4).cgColor
        searchCurrentLayer.fillColor = UIColor(red: 1, green: 0.6, blue: 0, alpha: 0.45).cgColor
        searchCurrentLayer.strokeColor = UIColor(red: 0.95, green: 0.45, blue: 0, alpha: 0.95).cgColor
        searchCurrentLayer.lineWidth = 1.5
        for highlight in [searchLayer, searchCurrentLayer] {
            highlight.actions = Self.noActions
            content.layer.insertSublayer(highlight, below: ink.layer)
        }
        separator.actions = Self.noActions
        separator.backgroundColor = UIColor(white: 0.78, alpha: 1).cgColor
        layer.addSublayer(separator)
        ink.delegate = session
        ink.passthrough = { [weak self] point in
            self?.objectContains(point) ?? false
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        content.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, pageSize.width > 0 else { return }

        let scale = bounds.width / pageSize.width
        content.transform = .identity
        content.bounds = CGRect(origin: .zero, size: pageSize)
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if abs(scale - 1) > 0.001 {
            content.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        objectsLayer.frame = content.bounds
        ink.frame = content.bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        searchLayer.frame = content.bounds
        searchCurrentLayer.frame = content.bounds
        let hairline = 1 / max(UIScreen.main.scale, 1)
        separator.frame = CGRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline)
        CATransaction.commit()
    }

    // MARK: Search highlights

    /// Rectangles are in page points; `current` gets a stronger colour.
    func setSearchHighlights(_ rects: [CGRect], current: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        searchLayer.path = rects.isEmpty ? nil : Self.highlightPath(rects)
        searchCurrentLayer.path = current.map { Self.highlightPath([$0]) }
        CATransaction.commit()
    }

    private static func highlightPath(_ rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        for rect in rects {
            let box = rect.insetBy(dx: -3, dy: -2)
            guard box.width > 0, box.height > 0 else { continue }
            let corner = min(4, box.width / 2, box.height / 2)
            path.addRoundedRect(in: box, cornerWidth: corner, cornerHeight: corner)
        }
        return path
    }

    // MARK: Tools

    func apply(tools: ToolState) {
        ink.config = tools.inkConfig
        ink.isUserInteractionEnabled = tools.tool != .hand

        objectsInteractive = tools.tool == .hand || tools.tool == .text
        tapToEdit = tools.tool == .text
        for view in objectViews.values {
            view.isInteractive = objectsInteractive
            view.tapToEdit = tapToEdit
        }
    }

    private func objectContains(_ point: CGPoint) -> Bool {
        guard objectsInteractive else { return false }
        return objectViews.values.contains { $0.frame.insetBy(dx: -14, dy: -14).contains(point) }
    }

    // MARK: Objects

    func reloadObjects(_ objects: [PageObject]) {
        let wanted = Set(objects.map { $0.id })
        for (id, view) in Array(objectViews) where !wanted.contains(id) {
            view.removeFromSuperview()
            objectViews[id] = nil
        }

        for object in objects {
            if let existing = objectViews[object.id] {
                existing.update(object: object)
            } else {
                let image = object.hasImage ? session?.image(for: object) : nil
                let view = PageObjectView(object: object, image: image)
                view.onSelect = { [weak self] id in self?.session?.selectObject(id) }
                view.onCommit = { [weak self] updated in self?.session?.commitObject(updated) }
                view.onTextChange = { [weak self] typed in self?.session?.textObjectChanged(typed) }
                view.makeFormatBar = { [weak self] in
                    self?.session.map { TextFormatAccessory(session: $0) }
                }
                view.onReveal = { [weak self] overlap in
                    _ = (self?.session?.pdfView as? NotePDFView)?.scrollPages(by: overlap)
                }
                view.onDrag = { [weak self, weak view] point in
                    guard let session = self?.session else { return }
                    guard let point = point else {
                        session.dragging(atWindowPoint: nil, follow: nil)
                        return
                    }
                    session.dragging(atWindowPoint: point) { [weak view] at in view?.continueMove(atWindowPoint: at) }
                }
                view.onGhost = { [weak self] ghost, frame in self?.session?.setDragGhost(ghost, windowFrame: frame) }
                view.onMoveOffPage = { [weak self] moved, point in
                    self?.session?.moveObject(moved, droppedAt: point) ?? false
                }
                view.isInteractive = objectsInteractive
                view.tapToEdit = tapToEdit
                view.isSelectedObject = (session?.selectedObjectID == object.id)
                objectsLayer.addSubview(view)
                objectViews[object.id] = view
            }
        }
    }

    func setSelected(_ id: UUID?) {
        for (objectID, view) in objectViews {
            view.isSelectedObject = (objectID == id)
        }
    }

    func beginEditing(_ id: UUID) {
        objectViews[id]?.beginEditing()
    }

    /// A tap anywhere else on the page lets go of whatever is selected – a snapped shape, a
    /// lasso selection, a text box or picture – and you're straight back to writing.
    @objc private func backgroundTapped(_ gesture: UITapGestureRecognizer) {
        if !ink.hitsSelection(at: gesture.location(in: ink)) {
            session?.clearInkSelection()
        }
        session?.selectObject(nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let view = current {
            if view is PageObjectView { return false }
            current = view.superview
        }
        return true
    }
}
