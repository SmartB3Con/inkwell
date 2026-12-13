import CoreGraphics

enum ImagePlacement {
    static func fit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let factor = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        let width = size.width * factor, height = size.height * factor
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    /// Project the corner movement onto the diagonal, keeping the handle on the page.
    static func resize(_ frame: CGRect, translation: CGPoint, in bounds: CGRect) -> CGSize {
        let w = frame.width, h = frame.height
        guard w > 0, h > 0 else { return frame.size }
        let desired = 1 + (translation.x * w + translation.y * h) / (w * w + h * h)
        let limit = min((bounds.maxX - frame.minX) / w, (bounds.maxY - frame.minY) / h)
        let scale = min(max(0, limit), max(min(1, 44 / max(w, h)), desired))
        return CGSize(width: w * scale, height: h * scale)
    }
}
