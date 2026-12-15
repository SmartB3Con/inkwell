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
final class PageOverlayView: UIView, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    let pageID: UUID
    let pageSize: CGSize
    let ink: InkCanvasView

    private weak var session: NoteSession?
    private let content = UIView()
    private let objectsLayer = PassthroughView()
    private var objectViews: [UUID: PageObjectView] = [:]
    private var objectsInteractive = false
    private var selectingImages = false
    private var tapToEdit = false
    private lazy var pasteMenu = UIEditMenuInteraction(delegate: self)
    /// The tool writes on pages (not the Hand).
    private var toolUsesInk = true
    /// Speedrun: this page's time is up and it's locked.
    private(set) var isVaulted = false
    private var vaultView: VaultCover?

    // Search matches (under the ink, like a highlighter) and the thin line where pages meet.
    private let searchLayer = CAShapeLayer()
    private let searchCurrentLayer = CAShapeLayer()
    private let separator = CALayer()
    private var examinerStars: [(UILabel, Double)] = []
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
        for (label, position) in session.examinerQuestions(on: pageID) {
            let star = UILabel()
            star.text = "★"
            star.textColor = .systemOrange
            star.font = .systemFont(ofSize: 20, weight: .bold)
            star.accessibilityLabel = "Examiner report identified \(label) as difficult"
            star.isAccessibilityElement = true
            content.addSubview(star)
            examinerStars.append((star, position))
        }
        ink.delegate = session
        ink.passthrough = { [weak self] point in
            self?.objectContains(point) ?? false
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        content.addGestureRecognizer(tap)
        content.addInteraction(pasteMenu)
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
        for (star, position) in examinerStars {
            star.frame = CGRect(x: max(0, pageSize.width - 30), y: max(0, min(pageSize.height - 24, pageSize.height * CGFloat(position))), width: 24, height: 24)
            content.bringSubviewToFront(star)
        }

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
        if tools.tool != .lasso { pasteMenu.dismissMenu() }
        ink.config = tools.inkConfig
        toolUsesInk = tools.tool != .hand
        ink.isUserInteractionEnabled = toolUsesInk && !isVaulted

        objectsInteractive = tools.tool == .hand || tools.tool == .text
        selectingImages = tools.tool == .lasso
        tapToEdit = tools.tool == .text
        for view in objectViews.values {
            view.isInteractive = canManipulate(view)
            view.tapToEdit = tapToEdit
        }
    }

    /// Locks the page (a speedrun's time for it is up) until `opens`, or unlocks it.
    func setVaulted(_ vaulted: Bool, opens: Date?) {
        vaultView?.opens = opens
        guard vaulted != isVaulted else { return }
        isVaulted = vaulted
        ink.isLocked = vaulted
        ink.isUserInteractionEnabled = toolUsesInk && !vaulted
        if vaulted {
            for view in objectViews.values { view.isInteractive = false }
            let cover = VaultCover(frame: bounds)
            cover.opens = opens
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.alpha = 0
            addSubview(cover)
            vaultView = cover
            UIView.animate(withDuration: 0.35) { cover.alpha = 1 }
        } else if let cover = vaultView {
            for view in objectViews.values { view.isInteractive = canManipulate(view) }
            vaultView = nil
            UIView.animate(withDuration: 0.25, animations: { cover.alpha = 0 }, completion: { _ in cover.removeFromSuperview() })
        }
    }

    // Lasso first tests ink and taps on the canvas. Only the selected image receives
    // drags, so you can still circle handwriting on top of a full-page photo.
    private func canManipulate(_ view: PageObjectView) -> Bool {
        !isVaulted && (objectsInteractive || (selectingImages && view.object.hasImage && view.isSelectedObject))
    }

    private func objectContains(_ point: CGPoint) -> Bool {
        guard !isVaulted, objectsInteractive || selectingImages else { return false }
        return objectsLayer.hitTest(point, with: nil) != nil
    }

    func imageID(at point: CGPoint) -> UUID? {
        guard !isVaulted else { return nil }
        return objectsLayer.subviews.reversed().compactMap { $0 as? PageObjectView }
            .first { $0.object.hasImage && $0.frame.contains(point) }?.object.id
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
                view.isSelectedObject = (session?.selectedObjectID == object.id)
                view.isInteractive = canManipulate(view)
                view.tapToEdit = tapToEdit
                objectsLayer.addSubview(view)
                objectViews[object.id] = view
            }
        }
    }

    func setSelected(_ id: UUID?) {
        for (objectID, view) in objectViews {
            view.isSelectedObject = (objectID == id)
            view.isInteractive = canManipulate(view)
        }
    }

    func beginEditing(_ id: UUID) {
        objectViews[id]?.beginEditing()
    }

    /// A tap anywhere else on the page lets go of whatever is selected – a snapped shape, a
    /// lasso selection, a text box or picture – and you're straight back to writing.
    @objc private func backgroundTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: ink)
        if session?.tools.tool == .lasso {
            guard !isVaulted, !ink.hitsSelection(at: point), ink.shouldBeginInput() else { return }
            session?.inkCanvas(ink, didTapSelectAt: point, allowPaste: true)
            return
        }
        if !ink.hitsSelection(at: point) {
            session?.clearInkSelection()
        }
        session?.selectObject(nil)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if session?.tools.tool == .lasso,
           touch.type != .direct || ink.acceptsFingerTouch(at: touch.location(in: ink)) {
            // The ink recognizer dispatches these taps after ruling out a lasso or drag.
            return false
        }
        var current: UIView? = touch.view
        while let view = current {
            if view is PageObjectView { return false }
            current = view.superview
        }
        return true
    }

    func offerImagePaste(at point: CGPoint) {
        guard !isVaulted, content.bounds.contains(point), UIPasteboard.general.hasImages else { return }
        pasteMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let paste = UIAction(title: "Paste Image", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
            guard let self = self, !self.isVaulted, self.session?.tools.tool == .lasso,
                  let image = UIPasteboard.general.image else { return }
            self.session?.addImage(image, pageID: self.pageID, at: configuration.sourcePoint)
        }
        return UIMenu(children: [paste])
    }
}

/// Over a vaulted page: the page dimmed, with a lock and when it opens again. Touches go
/// through to scrolling (the ink underneath is locked).
final class VaultCover: UIView {
    private let badge = UIView()
    private let title = UILabel()
    private let detail = UILabel()

    var opens: Date? {
        didSet { detail.text = opens.map { "Opens at " + $0.formatted(date: .omitted, time: .shortened) } ?? "Time's up" }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 1, alpha: 0.55)

        badge.backgroundColor = UIColor(red: 0.1, green: 0.12, blue: 0.19, alpha: 0.92)
        badge.layer.cornerRadius = 18
        badge.layer.cornerCurve = .continuous
        badge.layer.shadowColor = UIColor.black.cgColor
        badge.layer.shadowOpacity = 0.25
        badge.layer.shadowRadius = 12
        badge.layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(badge)

        let lock = UIImageView(image: UIImage(systemName: "lock.fill"))
        lock.tintColor = .white
        lock.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
        title.text = "Vaulted"
        title.font = .systemFont(ofSize: 17, weight: .bold)
        title.textColor = .white
        detail.font = .systemFont(ofSize: 13, weight: .medium)
        detail.textColor = UIColor(white: 1, alpha: 0.7)
        detail.text = "Time's up"
        let text = UIStackView(arrangedSubviews: [title, detail])
        text.axis = .vertical
        text.spacing = 1
        let row = UIStackView(arrangedSubviews: [lock, text])
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -20),
            row.topAnchor.constraint(equalTo: badge.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -12)
        ])
        isAccessibilityElement = true
        accessibilityLabel = "Vaulted: this page's time is up"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = badge.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        // Near the top, so it's in sight when the page starts on screen.
        badge.frame = CGRect(x: (bounds.width - size.width) / 2, y: min(80, bounds.height / 4), width: size.width, height: size.height)
    }
}
