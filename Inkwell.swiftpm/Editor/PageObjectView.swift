import UIKit

/// A movable, resizable text box or image on a page. Hand and Text can grab objects. Lasso can grab the selected image.
final class PageObjectView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    private(set) var object: PageObject

    var onSelect: ((UUID) -> Void)?
    var onCommit: ((PageObject) -> Void)?
    /// Every keystroke while typing (the note keeps the text; it's saved when typing ends).
    var onTextChange: ((PageObject) -> Void)?
    /// Floats a copy above every page while moving (window frame; nil view = move it, nil frame = remove).
    var onGhost: ((UIView?, CGRect?) -> Void)?
    /// Let go with its centre off the page: returns true if another page took it.
    var onMoveOffPage: ((PageObject, CGPoint) -> Bool)?
    /// Being dragged at this window point (nil: let go), so the pages can scroll near the edge.
    var onDrag: ((CGPoint?) -> Void)?
    /// The formatting bar shown above the keyboard while typing in a text box.
    var makeFormatBar: (() -> UIView?)?
    /// The keyboard would cover the box by this much: scroll the pages up by it.
    var onReveal: ((CGFloat) -> Void)?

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
    private let placeholder = UILabel()
    private var keyboardObserver: NSObjectProtocol?
    private let handle = UIView()
    private let movePan = UIPanGestureRecognizer()
    private var startFrame: CGRect = .zero
    /// Where a move started, in the page's coordinates.
    private var moveStart: CGPoint = .zero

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
            placeholder.text = "Type here"
            placeholder.textColor = UIColor(white: 0.55, alpha: 1)
            placeholder.isUserInteractionEnabled = false
            placeholder.isHidden = true
            addSubview(placeholder)
            layer.cornerCurve = .continuous
            applyTextStyle()
        }

        // Resize handle (44pt touch target around an 18pt dot)
        handle.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        let dot = UIView(frame: CGRect(x: 13, y: 13, width: 18, height: 18))
        dot.backgroundColor = .white
        dot.layer.cornerRadius = 9
        dot.layer.borderWidth = 2
        dot.layer.borderColor = Theme.uiAccent.cgColor
        dot.layer.shadowOpacity = 0.15
        dot.layer.shadowRadius = 3
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        dot.isUserInteractionEnabled = false
        handle.addSubview(dot)
        handle.isHidden = true
        addSubview(handle)

        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizePan.maximumNumberOfTouches = 1
        resizePan.delegate = self
        handle.addGestureRecognizer(resizePan)
        movePan.maximumNumberOfTouches = 1

        movePan.addTarget(self, action: #selector(handleMove(_:)))
        movePan.delegate = self
        addGestureRecognizer(movePan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        if object.kind == .text {
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
            tap.require(toFail: doubleTap)
        }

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
        placeholder.frame = bounds.inset(by: textView.textContainerInset)
        placeholder.frame.size.height = min(placeholder.frame.height, (placeholder.font?.lineHeight ?? 20) + 2)
        handle.center = CGPoint(x: bounds.maxX, y: bounds.maxY)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !handle.isHidden, handle.frame.contains(point) { return true }
        return super.point(inside: point, with: event)
    }

    private func updateChrome() {
        updateBorder()
        handle.isHidden = !isSelectedObject
        if !isSelectedObject { textView.resignFirstResponder() }
    }

    /// Typing: a soft tinted card with an accent outline and a gentle shadow. Selected: the
    /// accent outline. Otherwise a text box's own border, if it has one.
    private func updateBorder() {
        let editing = object.kind == .text && textView.isFirstResponder
        let style = object.textStyle ?? TextBoxStyle()
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = editing ? 0.12 : 0
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        if editing && style.fillHex == nil {
            backgroundColor = Theme.uiAccent.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).withAlphaComponent(0.06)
        } else {
            backgroundColor = style.fillHex.map { UIColor(hex: $0) } ?? .clear
        }
        layer.cornerRadius = editing || style.fillHex != nil || style.borderHex != nil ? 8 : 0
        placeholder.isHidden = !(editing && object.text.isEmpty)
        if isSelectedObject {
            layer.borderWidth = editing ? 2 : 1.5
            layer.borderColor = Theme.uiAccent.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                .withAlphaComponent(editing ? 0.85 : 0.7).cgColor
        } else if object.kind == .text, let border = style.borderHex {
            layer.borderWidth = 1.5
            layer.borderColor = UIColor(hex: border).cgColor
        } else {
            layer.borderWidth = 0
        }
    }

    private func applyTextStyle() {
        guard object.kind == .text else { return }
        let style = object.textStyle ?? TextBoxStyle()
        let attributes = style.attributes(size: object.fontSize, colorHex: object.colorHex)
        let editing = textView.isFirstResponder
        let selection = textView.selectedRange
        textView.attributedText = NSAttributedString(string: object.text, attributes: attributes)
        textView.typingAttributes = attributes
        if editing {
            let length = (object.text as NSString).length
            let start = min(selection.location, length)
            textView.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
        }
        placeholder.font = style.font(size: object.fontSize)
        placeholder.textAlignment = style.alignment.textAlignment
        updateBorder()
    }

    func update(object newObject: PageObject) {
        object = newObject
        frame = newObject.frame
        guard object.kind == .text else { return }
        applyTextStyle()
        // A bigger font or a bullet list: the box grows to fit (kept once you're not typing).
        if growToFitText(), !textView.isFirstResponder,
           !object.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onCommit?(object)
        }
    }

    /// Makes the box tall enough for its text. Returns whether it grew.
    @discardableResult
    private func growToFitText() -> Bool {
        guard object.kind == .text, bounds.width > 0 else { return false }
        let fitting = textView.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        let height = max(36, ceil(fitting.height))
        guard height > bounds.height + 0.5 else { return false }
        object.frame.size.height = height
        frame = object.frame
        return true
    }

    // MARK: Gestures

    /// A drag that starts on the resize handle must not also move the object.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === movePan, let touched = touch.view else { return true }
        return touched !== handle && !touched.isDescendant(of: handle)
    }

    // One-finger image drags take precedence over the enclosing PDF scroll view.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let scroll = otherGestureRecognizer.view as? UIScrollView,
              isDescendant(of: scroll) else { return false }
        return otherGestureRecognizer === scroll.panGestureRecognizer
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
            let point = gesture.location(in: container)
            let delta = gesture.translation(in: container)
            moveStart = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            onSelect?(object.id)
            // A copy floats above every page, so it can be dragged onto another one.
            if let ghost = snapshotView(afterScreenUpdates: false) {
                onGhost?(ghost, container.convert(frame, to: nil))
                alpha = 0
            }
            move(to: point)
        case .changed:
            move(to: gesture.location(in: container))
            onDrag?(gesture.location(in: nil))
        case .ended, .cancelled:
            if gesture.state == .ended { move(to: gesture.location(in: container)) }
            onDrag?(nil)
            onGhost?(nil, nil)
            alpha = 1
            if gesture.state == .cancelled {
                object.frame = startFrame
                frame = startFrame
                return
            }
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

    /// Follows the finger (page coordinates, so it keeps up while the pages scroll).
    private func move(to point: CGPoint) {
        guard let container = superview else { return }
        var next = startFrame.offsetBy(dx: point.x - moveStart.x, dy: point.y - moveStart.y)
        let limits = container.bounds
        next.origin.x = min(max(next.origin.x, -next.width + 40), limits.width - 40)
        object.frame = next
        frame = next
        onGhost?(nil, container.convert(next, to: nil))
    }

    /// The pages scrolled under a finger holding this still: it keeps up.
    func continueMove(atWindowPoint point: CGPoint) {
        guard let container = superview, movePan.state == .began || movePan.state == .changed else { return }
        move(to: container.convert(point, from: nil))
    }

    @objc private func handleResize(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview else { return }
        switch gesture.state {
        case .began:
            startFrame = object.frame
        case .changed, .ended:
            break
        case .cancelled, .failed:
            object.frame = startFrame
            frame = startFrame
            return
        default:
            return
        }
        let translation = gesture.translation(in: container)
        var next = startFrame
        if object.hasImage {
            next.size = ImagePlacement.resize(startFrame, translation: translation, in: container.bounds)
        } else {
            next.size = CGSize(width: max(48, startFrame.width + translation.x),
                               height: max(36, startFrame.height + translation.y))
        }
        object.frame = next
        frame = next
        if gesture.state == .ended { onCommit?(object) }
    }

    // MARK: Text editing

    func beginEditing() {
        guard object.kind == .text else { return }
        textView.isUserInteractionEnabled = true
        textView.isEditable = true
        textView.isSelectable = true
        movePan.isEnabled = false
        if textView.inputAccessoryView == nil {
            textView.inputAccessoryView = makeFormatBar?()
        }
        textView.becomeFirstResponder()
        updateBorder()
        watchKeyboard()
    }

    /// While typing, the keyboard mustn't cover the box: the pages scroll it into view.
    private func watchKeyboard() {
        guard keyboardObserver == nil else { return }
        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self, self.textView.isFirstResponder, let window = self.window,
                  let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let keyboardTop = window.convert(end, from: nil).minY
            let boxBottom = self.convert(self.bounds, to: window).maxY
            let overlap = boxBottom + 24 - keyboardTop
            if overlap > 0 { self.onReveal?(overlap) }
        }
    }

    private func stopWatchingKeyboard() {
        if let observer = keyboardObserver { NotificationCenter.default.removeObserver(observer) }
        keyboardObserver = nil
    }

    deinit {
        stopWatchingKeyboard()
    }

    func textViewDidChange(_ textView: UITextView) {
        object.text = textView.text
        placeholder.isHidden = !object.text.isEmpty
        growToFitText()
        onTextChange?(object)
    }

    /// Return on a bulleted line starts the next bullet; return on an empty bullet ends the list.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n" else { return true }
        let current = textView.text as NSString
        let lineRange = current.lineRange(for: NSRange(location: range.location, length: 0))
        let line = current.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let bullet = TextBoxStyle.bullet
        let bulletLength = (bullet as NSString).length
        guard line.hasPrefix(bullet) else { return true }
        let storage = textView.textStorage
        if line == bullet {
            storage.replaceCharacters(in: NSRange(location: lineRange.location, length: bulletLength), with: "")
            textView.selectedRange = NSRange(location: lineRange.location, length: 0)
        } else {
            storage.replaceCharacters(in: range, with: NSAttributedString(string: "\n" + bullet, attributes: textView.typingAttributes))
            textView.selectedRange = NSRange(location: range.location + 1 + bulletLength, length: 0)
        }
        textViewDidChange(textView)
        return false
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        object.text = textView.text
        textView.isEditable = false
        textView.isSelectable = false
        textView.isUserInteractionEnabled = false
        movePan.isEnabled = true
        stopWatchingKeyboard()
        updateBorder()
        onCommit?(object)
    }
}
