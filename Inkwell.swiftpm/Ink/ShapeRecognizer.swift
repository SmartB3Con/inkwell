import UIKit

struct RecognizedShape {
    var points: [CGPoint]
    var isLine: Bool
}

/// "Draw and hold" shape snapping: lines, triangles, rectangles, pentagons, circles and ellipses.
enum ShapeRecognizer {

    static func recognize(_ input: [CGPoint]) -> RecognizedShape? {
        guard input.count >= 3 else { return nil }
        let box = boundingBox(input)
        let diagonal = hypot(box.width, box.height)
        guard diagonal > 10 else { return nil }

        let first = input[0]
        let last = input[input.count - 1]
        let pathLength = length(of: input)
        let chord = InkGeometry.distance(first, last)

        // 1. Straight line
        if chord > pathLength * 0.85 {
            let deviation = input.map { InkGeometry.distance(from: $0, toSegment: first, last) }.max() ?? 0
            if deviation < max(3, chord * 0.06) {
                let end = snappedLineEnd(from: first, to: last)
                return RecognizedShape(points: densify([first, end], closed: false), isLine: true)
            }
        }

        // Everything else must be a closed shape.
        guard chord < max(14, pathLength * 0.2) else { return nil }

        // 2. Polygon
        var loop = input
        loop.append(first)
        var corners = rdp(loop, epsilon: diagonal * 0.08)
        if corners.count > 1 { corners.removeLast() }
        corners = removeStraightCorners(corners)
        if (3...5).contains(corners.count) {
            let error = averageDistance(input, toPolygon: corners)
            if error < diagonal * 0.05 {
                if corners.count == 4, let rectangle = regularRectangle(corners) {
                    return RecognizedShape(points: densify(rectangle, closed: true), isLine: false)
                }
                return RecognizedShape(points: densify(corners, closed: true), isLine: false)
            }
        }

        // 3. Ellipse / circle
        let a = box.width / 2
        let b = box.height / 2
        guard a > 5, b > 5 else { return nil }
        let center = CGPoint(x: box.midX, y: box.midY)
        var error: CGFloat = 0
        for p in input {
            let nx = (p.x - center.x) / a
            let ny = (p.y - center.y) / b
            error += abs(sqrt(nx * nx + ny * ny) - 1)
        }
        error /= CGFloat(input.count)
        guard error < 0.16 else { return nil }

        var rx = a
        var ry = b
        if abs(a - b) / max(a, b) < 0.12 {
            let r = (a + b) / 2
            rx = r
            ry = r
        }
        let steps = max(48, Int((rx + ry) * 0.8))
        var points: [CGPoint] = []
        points.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
            points.append(CGPoint(x: center.x + rx * cos(t), y: center.y + ry * sin(t)))
        }
        return RecognizedShape(points: points, isLine: false)
    }

    // MARK: Helpers

    static func snappedLineEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return end }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4
        let snapped = (angle / step).rounded() * step
        guard abs(angle - snapped) < 0.07 else { return end }
        return CGPoint(x: start.x + cos(snapped) * length, y: start.y + sin(snapped) * length)
    }

    static func densify(_ corners: [CGPoint], closed: Bool) -> [CGPoint] {
        guard let first = corners.first else { return [] }
        var polygon = corners
        if closed { polygon.append(first) }
        var out: [CGPoint] = [first]
        for i in 1..<polygon.count {
            let a = polygon[i - 1]
            let b = polygon[i]
            let steps = max(1, Int(InkGeometry.distance(a, b) / 1.5))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }

    private static func boundingBox(_ points: [CGPoint]) -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func length(of points: [CGPoint]) -> CGFloat {
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += InkGeometry.distance(points[i - 1], points[i])
        }
        return total
    }

    /// Ramer–Douglas–Peucker simplification.
    private static func rdp(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        let first = points[0]
        let last = points[points.count - 1]
        var maxDistance: CGFloat = 0
        var index = 0
        for i in 1..<(points.count - 1) {
            let d = InkGeometry.distance(from: points[i], toSegment: first, last)
            if d > maxDistance {
                maxDistance = d
                index = i
            }
        }
        guard maxDistance > epsilon else { return [first, last] }
        let left = rdp(Array(points[0...index]), epsilon: epsilon)
        let right = rdp(Array(points[index...]), epsilon: epsilon)
        return Array(left.dropLast()) + right
    }

    /// Removes vertices where the outline barely changes direction.
    private static func removeStraightCorners(_ corners: [CGPoint]) -> [CGPoint] {
        guard corners.count > 3 else { return corners }
        var result = corners
        var changed = true
        while changed && result.count > 3 {
            changed = false
            for i in 0..<result.count {
                let prev = result[(i + result.count - 1) % result.count]
                let cur = result[i]
                let next = result[(i + 1) % result.count]
                let v1 = CGVector(dx: cur.x - prev.x, dy: cur.y - prev.y)
                let v2 = CGVector(dx: next.x - cur.x, dy: next.y - cur.y)
                let l1 = hypot(v1.dx, v1.dy)
                let l2 = hypot(v2.dx, v2.dy)
                guard l1 > 0, l2 > 0 else {
                    result.remove(at: i)
                    changed = true
                    break
                }
                let cosine = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
                if cosine > 0.9 {   // turns less than ~25°
                    result.remove(at: i)
                    changed = true
                    break
                }
            }
        }
        return result
    }

    private static func averageDistance(_ points: [CGPoint], toPolygon corners: [CGPoint]) -> CGFloat {
        var total: CGFloat = 0
        for p in points {
            var best = CGFloat.greatestFiniteMagnitude
            for i in 0..<corners.count {
                let a = corners[i]
                let b = corners[(i + 1) % corners.count]
                best = min(best, InkGeometry.distance(from: p, toSegment: a, b))
            }
            total += best
        }
        return total / CGFloat(max(points.count, 1))
    }

    /// Turns a rough quadrilateral with ~90° corners into a clean rectangle.
    private static func regularRectangle(_ c: [CGPoint]) -> [CGPoint]? {
        guard c.count == 4 else { return nil }
        for i in 0..<4 {
            let prev = c[(i + 3) % 4]
            let cur = c[i]
            let next = c[(i + 1) % 4]
            let v1 = CGVector(dx: prev.x - cur.x, dy: prev.y - cur.y)
            let v2 = CGVector(dx: next.x - cur.x, dy: next.y - cur.y)
            let l1 = hypot(v1.dx, v1.dy)
            let l2 = hypot(v2.dx, v2.dy)
            guard l1 > 0, l2 > 0 else { return nil }
            let cosine = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
            if abs(cosine) > 0.3 { return nil }
        }

        var angle = atan2(c[1].y - c[0].y, c[1].x - c[0].x)
        let quarter = CGFloat.pi / 2
        let snapped = (angle / quarter).rounded() * quarter
        if abs(angle - snapped) < 0.1 { angle = snapped }

        let center = CGPoint(
            x: c.reduce(0) { $0 + $1.x } / 4,
            y: c.reduce(0) { $0 + $1.y } / 4
        )
        let toLocal = CGAffineTransform(rotationAngle: -angle)
        let local = c.map { CGPoint(x: $0.x - center.x, y: $0.y - center.y).applying(toLocal) }
        let minX = local.map { $0.x }.min() ?? 0
        let maxX = local.map { $0.x }.max() ?? 0
        let minY = local.map { $0.y }.min() ?? 0
        let maxY = local.map { $0.y }.max() ?? 0

        let toWorld = CGAffineTransform(rotationAngle: angle)
        return [
            CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
            CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)
        ].map {
            let p = $0.applying(toWorld)
            return CGPoint(x: p.x + center.x, y: p.y + center.y)
        }
    }
}
