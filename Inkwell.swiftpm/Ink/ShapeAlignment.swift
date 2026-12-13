import CoreGraphics

/// Built once per gesture from nearby geometric ink, never from ordinary handwriting.
struct ShapeAlignment {
    var targets: [CGPoint] = []
    var x: [CGFloat] = []
    var y: [CGFloat] = []

    mutating func addLine(_ start: CGPoint, _ end: CGPoint) {
        targets += [start, end]
        x += [start.x, end.x]
        y += [start.y, end.y]
    }

    mutating func addOutline(_ box: CGRect) {
        guard !box.isNull, !box.isEmpty else { return }
        x += [box.minX, box.midX, box.maxX]
        y += [box.minY, box.midY, box.maxY]
        targets += [CGPoint(x: box.midX, y: box.midY), CGPoint(x: box.midX, y: box.minY),
                    CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.minX, y: box.midY),
                    CGPoint(x: box.maxX, y: box.midY)]
    }

    func nearest(_ point: CGPoint, within reach: CGFloat) -> CGPoint? {
        var best: CGPoint?
        var limit = reach
        for candidate in targets {
            let gap = hypot(point.x - candidate.x, point.y - candidate.y)
            if gap <= limit { best = candidate; limit = gap }
        }
        return best
    }

    struct Offset {
        var delta: CGVector
        var guideX: CGFloat?
        var guideY: CGFloat?
    }

    func aligned(_ box: CGRect, by delta: CGVector, reach: CGFloat) -> Offset {
        let moved = box.offsetBy(dx: delta.dx, dy: delta.dy)
        func correction(_ values: [CGFloat], _ anchors: [CGFloat]) -> (CGFloat, CGFloat?) {
            var distance: CGFloat = 0
            var best: CGFloat?
            for target in anchors {
                for value in values {
                    let change = target - value
                    if abs(change) <= reach && (best == nil || abs(change) < abs(distance)) {
                        distance = change
                        best = target
                    }
                }
            }
            return (distance, best)
        }
        let (dx, gx) = correction([moved.minX, moved.midX, moved.maxX], x)
        let (dy, gy) = correction([moved.minY, moved.midY, moved.maxY], y)
        return Offset(delta: CGVector(dx: delta.dx + dx, dy: delta.dy + dy), guideX: gx, guideY: gy)
    }
}
