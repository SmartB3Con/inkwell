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
        ink.delegate = session
        ink.passthrough = { [weak self] point in
            self?.objectContains(point) ?? false
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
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
                let image = object.kind == .image ? session?.image(for: object) : nil
                let view = PageObjectView(object: object, image: image)
                view.onSelect = { [weak self] id in self?.session?.selectObject(id) }
                view.onCommit = { [weak self] updated in self?.session?.commitObject(updated) }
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

    @objc private func backgroundTapped() {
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
