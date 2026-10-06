import UIKit

/// A movable, resizable text box or image on a page. Only interactive while the Hand tool is active.
final class PageObjectView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    private(set) var object: PageObject

    var onSelect: ((UUID) -> Void)?
    var onCommit: ((PageObject) -> Void)?
    /// Floats a copy above every page while moving (window frame; nil view = move it, nil frame = remove).
    var onGhost: ((UIView?, CGRect?) -> Void)?
    /// Let go with its centre off the page: returns true if another page took it.
    var onMoveOffPage: ((PageObject, CGPoint) -> Bool)?

    var isInteractive = false {
        didSet {
            isUserInteractionEnabled = isInteractive
            if !isInteractive { textView.resignFirstResponder() }
        }
    }

    var isSelectedObject = false {
        didSet { updateChrome() }
    }

    /// Text tool: a single tap on a text box starts editing it.
    var tapToEdit = false

    private let imageView = UIImageView()
    private let textView = UITextView()
    private let handle = UIView()
    private let movePan = UIPanGestureRecognizer()
    private var startFrame: CGRect = .zero

    init(object: PageObject, image: UIImage?) {
        self.object = object
        super.init(frame: object.frame)
        isUserInteractionEnabled = false
        clipsToBounds = false

        switch object.kind {
        case .image, .math:
            imageView.image = image
            imageView.contentMode = .scaleToFill
            imageView.isUserInteractionEnabled = false
            addSubview(imageView)
        case .text:
            textView.backgroundColor = .clear
            textView.isScrollEnabled = false
            textView.isEditable = false
            textView.isSelectable = false
            textView.isUserInteractionEnabled = false
            textView.textContainerInset = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
            textView.textContainer.lineFragmentPadding = 0
            textView.overrideUserInterfaceStyle = .light
            textView.delegate = self
            addSubview(textView)
            applyTextStyle()
        }

        // Resize handle (44pt touch target around an 18pt dot)
        handle.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        let dot = UIView(frame: CGRect(x: 13, y: 13, width: 18, height: 18))
        dot.backgroundColor = .white
        dot.layer.cornerRadius = 9
        dot.layer.borderWidth = 2
        dot.layer.borderColor = UIColor.systemBlue.cgColor
        dot.isUserInteractionEnabled = false
        handle.addSubview(dot)
        handle.isHidden = true
        addSubview(handle)

        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        handle.addGestureRecognizer(resizePan)

        movePan.addTarget(self, action: #selector(handleMove(_:)))
        movePan.delegate = self
        addGestureRecognizer(movePan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        tap.require(toFail: doubleTap)

        updateChrome()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout & style

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        textView.frame = bounds
        handle.center = CGPoint(x: bounds.maxX, y: bounds.maxY)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !handle.isHidden, handle.frame.contains(point) { return true }
        return super.point(inside: point, with: event)
    }

    private func updateChrome() {
        layer.borderWidth = isSelectedObject ? 1.5 : 0
        layer.borderColor = UIColor.systemBlue.cgColor
        handle.isHidden = !isSelectedObject
        if !isSelectedObject { textView.resignFirstResponder() }
    }

    private func applyTextStyle() {
        guard object.kind == .text else { return }
        textView.font = UIFont.systemFont(ofSize: object.fontSize)
        textView.textColor = UIColor(hex: object.colorHex)
        if textView.text != object.text {
            textView.text = object.text
        }
    }

    func update(object newObject: PageObject) {
        object = newObject
        frame = newObject.frame
        if object.kind == .text, !textView.isFirstResponder {
            applyTextStyle()
        } else if object.kind == .text {
            textView.font = UIFont.systemFont(ofSize: object.fontSize)
            textView.textColor = UIColor(hex: object.colorHex)
        }
    }

    // MARK: Gestures

    /// A drag that starts on the resize handle must not also move the object.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        return !touched.isDescendant(of: handle)
    }

    @objc private func handleTap() {
        onSelect?(object.id)
        if tapToEdit { beginEditing() }
    }

    @objc private func handleDoubleTap() {
        onSelect?(object.id)
        beginEditing()
    }

    @objc private func handleMove(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        switch gesture.state {
        case .began:
            startFrame = object.frame
            onSelect?(object.id)
            // A copy floats above every page, so it can be dragged onto another one.
            if let ghost = snapshotView(afterScreenUpdates: false) {
                onGhost?(ghost, container.convert(frame, to: nil))
                alpha = 0
            }
        case .changed:
            let translation = gesture.translation(in: container)
            var next = startFrame.offsetBy(dx: translation.x, dy: translation.y)
            let limits = container.bounds
            next.origin.x = min(max(next.origin.x, -next.width + 40), limits.width - 40)
            object.frame = next
            frame = next
            onGhost?(nil, container.convert(next, to: nil))
        case .ended, .cancelled:
            onGhost?(nil, nil)
            alpha = 1
            let center = CGPoint(x: object.frame.midX, y: object.frame.midY)
            if gesture.state == .ended, !container.bounds.contains(center),
               onMoveOffPage?(object, container.convert(center, to: nil)) == true {
                return
            }
            // Still on this page: keep at least a corner of it on the page.
            var next = object.frame
            next.origin.y = min(max(next.origin.y, -next.height + 40), container.bounds.height - 40)
            object.frame = next
            frame = next
            onCommit?(object)
        default:
            break
        }
    }

    @objc private func handleResize(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        switch gesture.state {
        case .began:
            startFrame = object.frame
        case .changed:
            let translation = gesture.translation(in: container)
            let width = max(48, startFrame.width + translation.x)
            let height: CGFloat
            if object.hasImage {
                height = width * startFrame.height / max(startFrame.width, 1)
            } else {
                height = max(36, startFrame.height + translation.y)
            }
            var next = startFrame
            next.size = CGSize(width: width, height: height)
            object.frame = next
            frame = next
        case .ended, .cancelled:
            onCommit?(object)
        default:
            break
        }
    }

    // MARK: Text editing

    func beginEditing() {
        guard object.kind == .text else { return }
        textView.isUserInteractionEnabled = true
        textView.isEditable = true
        textView.isSelectable = true
        movePan.isEnabled = false
        textView.becomeFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        object.text = textView.text
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        object.text = textView.text
        textView.isEditable = false
        textView.isSelectable = false
        textView.isUserInteractionEnabled = false
        movePan.isEnabled = true
        onCommit?(object)
    }
}
