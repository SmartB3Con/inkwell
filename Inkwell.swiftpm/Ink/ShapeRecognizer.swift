import UIKit

struct RecognizedShape {
    var points: [CGPoint]
    var kind: InkShapeKind
}

/// "Draw and hold" shape snapping: lines, triangles, rectangles, pentagons, circles and ellipses.
enum ShapeRecognizer {

    static func recognize(_ input: [CGPoint]) -> RecognizedShape? {
        guard input.count >= 3, input.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let box = boundingBox(input)
        let diagonal = hypot(box.width, box.height)
        guard diagonal > 10 else { return nil }

        let first = input[0]
        let last = input[input.count - 1]
        let pathLength = length(of: input)
        let chord = InkGeometry.distance(first, last)
        let samples = resample(input, count: 97)

        if chord > pathLength * 0.83, let endpoints = fitLine(samples, chord: chord) {
            return RecognizedShape(points: densify(endpoints, closed: false), kind: .line)
        }

        guard chord <= min(pathLength * 0.15, max(7, diagonal * 0.23)),
              min(box.width, box.height) > 8 else { return nil }
        let loop = Array(resample(input + [first], count: 97).dropLast())
        let ellipse = fitEllipse(loop, scale: diagonal)
        let polygon = fitPolygon(loop, scale: diagonal)
        // An ellipse can be approximated by many short edges. Prefer it when it fits
        // substantially better than straight edges, but keep clean, shallow corners.
        if let ellipse = ellipse, ellipse.error < (polygon?.error ?? .infinity) * 0.80 {
            return RecognizedShape(points: ellipse.points, kind: .outline)
        }
        if let polygon = polygon {
            return RecognizedShape(points: densify(polygon.points, closed: true), kind: .outline)
        }
        return nil
    }

    /// Equal arc lengths give each part of the drawing the same weight, even at a pause.
    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        let step = length(of: points) / CGFloat(count - 1)
        guard step > 0 else { return points }
        var output = [points[0]]
        var travelled: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let segment = InkGeometry.distance(a, b)
            guard segment > 0 else { continue }
            while output.count < count - 1, CGFloat(output.count) * step <= travelled + segment {
                let t = (CGFloat(output.count) * step - travelled) / segment
                output.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            travelled += segment
        }
        output.append(points[points.count - 1])
        return output
    }

    /// Orthogonal least squares: the leading covariance axis minimises perpendicular error.
    private static func fitLine(_ points: [CGPoint], chord: CGFloat) -> [CGPoint]? {
        let center = mean(points)
        var xx: CGFloat = 0, xy: CGFloat = 0, yy: CGFloat = 0
        for p in points {
            let x = p.x - center.x, y = p.y - center.y
            xx += x * x; xy += x * y; yy += y * y
        }
        let angle = atan2(2 * xy, xx - yy) / 2
        let ux = cos(angle), uy = sin(angle)
        let along = points.map { ($0.x - center.x) * ux + ($0.y - center.y) * uy }
        let across = points.map { abs(($0.y - center.y) * ux - ($0.x - center.x) * uy) }
        let rms = sqrt(across.reduce(0) { $0 + $1 * $1 } / CGFloat(points.count))
        guard rms <= max(1.7, chord * 0.023),
              (across.max() ?? 0) <= max(4, chord * 0.057) else { return nil }
        let a = along[0], b = along[along.count - 1]
        let backtrack = zip(along, along.dropFirst()).reduce(CGFloat(0)) {
            $0 + max(0, (b > a ? 1 : -1) * ($1.0 - $1.1))
        }
        guard backtrack <= chord * 0.08 else { return nil }
        let start = CGPoint(x: center.x + a * ux, y: center.y + a * uy)
        let end = CGPoint(x: center.x + b * ux, y: center.y + b * uy)
        return [start, snappedLineEnd(from: start, to: end)]
    }

    private static func mean(_ points: [CGPoint]) -> CGPoint {
        let n = CGFloat(points.count)
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }

    private typealias Fit = (points: [CGPoint], error: CGFloat)

    private static func fitPolygon(_ loop: [CGPoint], scale: CGFloat) -> Fit? {
        guard let opposite = loop.max(by: { InkGeometry.distance($0, loop[0]) < InkGeometry.distance($1, loop[0]) }),
              let pivot = loop.indices.max(by: { InkGeometry.distance(loop[$0], opposite) < InkGeometry.distance(loop[$1], opposite) })
        else { return nil }
        // Starting near a diameter extremum avoids making a mid-edge pen-down a corner.
        let closed = Array(loop[pivot...]) + Array(loop[...pivot])
        for tolerance: CGFloat in [0.046, 0.033, 0.023] {
            let corners = removeStraightCorners(Array(rdp(closed, epsilon: scale * tolerance).dropLast()))
            guard (3...6).contains(corners.count), convex(corners, scale: scale) else { continue }
            let fitted = regularRectangle(corners) ?? corners
            let error = rmsDistance(loop, toPolygon: fitted)
            if error <= max(1.8, scale * 0.023) {
                return (fitted, error)
            }
            let rawError = rmsDistance(loop, toPolygon: corners)
            if rawError <= max(1.5, scale * 0.019) {
                return (corners, rawError)
            }
        }
        return nil
    }

    private static func convex(_ corners: [CGPoint], scale: CGFloat) -> Bool {
        var sign: CGFloat = 0
        var perimeter: CGFloat = 0
        var totalTurn: CGFloat = 0
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count], c = corners[(i + 2) % corners.count]
            let x = b.x - a.x, y = b.y - a.y, u = c.x - b.x, v = c.y - b.y
            let side = hypot(x, y)
            guard side > scale * 0.08 else { return false }
            perimeter += side
            let cross = x * v - y * u
            if i == 0 { sign = cross >= 0 ? 1 : -1 }
            guard sign * cross > scale * scale * 0.008 else { return false }
            totalTurn += atan2(cross, x * u + y * v)
        }
        return perimeter > scale * 2 && abs(abs(totalTurn) - 2 * .pi) < 0.1
    }

    /// Fit a rotated conic in normalised coordinates, then check true radial residuals
    /// and winding so a partial arc, retrace or scribble cannot pass as a closed ellipse.
    private static func fitEllipse(_ points: [CGPoint], scale: CGFloat) -> Fit? {
        let origin = mean(points)
        var matrix = Array(repeating: Array(repeating: CGFloat(0), count: 6), count: 5)
        for point in points {
            let x = (point.x - origin.x) / scale, y = (point.y - origin.y) / scale
            let terms = [x * x, 2 * x * y, y * y, x, y]
            for i in 0..<5 {
                for j in 0..<5 { matrix[i][j] += terms[i] * terms[j] }
                matrix[i][5] += terms[i]
            }
        }
        for column in 0..<5 {
            guard let pivot = (column..<5).max(by: { abs(matrix[$0][column]) < abs(matrix[$1][column]) }),
                  abs(matrix[pivot][column]) > 1e-8 else { return nil }
            matrix.swapAt(column, pivot)
            let divisor = matrix[column][column]
            for j in column...5 { matrix[column][j] /= divisor }
            for i in 0..<5 where i != column {
                let factor = matrix[i][column]
                for j in column...5 { matrix[i][j] -= factor * matrix[column][j] }
            }
        }
        let a = matrix[0][5], b = matrix[1][5], c = matrix[2][5], d = matrix[3][5], e = matrix[4][5]
        let determinant = a * c - b * b
        guard a > 0, determinant > 0 else { return nil }
        let x = (b * e - c * d) / (2 * determinant), y = (b * d - a * e) / (2 * determinant)
        let center = CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        let normal = 1 - (d * x + e * y) / 2
        let angle = atan2(2 * b, a - c) / 2
        let spread = hypot(a - c, 2 * b)
        var rx = scale * sqrt(2 * normal / (a + c + spread))
        var ry = scale * sqrt(2 * normal / (a + c - spread))
        guard rx.isFinite, ry.isFinite, rx > 4, ry < scale * 0.75, rx / ry > 0.13 else { return nil }
        let cosA = cos(angle), sinA = sin(angle)
        var angles: [CGFloat] = []
        var squared: CGFloat = 0
        var peak: CGFloat = 0
        for p in points {
            let dx = p.x - center.x, dy = p.y - center.y
            let u = (dx * cosA + dy * sinA) / rx, v = (-dx * sinA + dy * cosA) / ry
            let radius = hypot(u, v)
            let error = abs(1 - radius)
            squared += error * error
            peak = max(peak, error)
            angles.append(atan2(v, u))
        }
        let rms = sqrt(squared / CGFloat(points.count))
        guard rms < 0.086, peak < 0.22 else { return nil }
        var winding: CGFloat = 0, travel: CGFloat = 0
        for i in angles.indices {
            let delta = angles[(i + 1) % angles.count] - angles[i]
            let step = atan2(sin(delta), cos(delta))
            guard abs(step) < 0.85 else { return nil }
            winding += step; travel += abs(step)
        }
        guard abs(abs(winding) - 2 * .pi) < 0.15, travel < 2 * .pi * 1.16 else { return nil }
        if rx / ry > 0.89 {
            rx = (rx + ry) / 2
            ry = rx
        }
        let steps = max(64, min(1024, Int((rx + ry) * .pi / 1.5)))
        let start = angles[0]
        let direction: CGFloat = winding >= 0 ? 1 : -1
        var result = (0..<steps).map { index -> CGPoint in
            let t = start + direction * CGFloat(index) * 2 * .pi / CGFloat(steps)
            let u = rx * cos(t), v = ry * sin(t)
            return CGPoint(x: center.x + u * cosA - v * sinA, y: center.y + u * sinA + v * cosA)
        }
        result.append(result[0])
        return (result, rms * sqrt(rx * ry))
    }

    // MARK: Helpers

    static func snappedLineEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return end }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4
        let direction = (angle / step).rounded()
        let snapped = direction * step
        let tolerance: CGFloat = Int(direction).isMultiple(of: 2) ? 0.12 : 0.085
        guard abs(angle - snapped) < tolerance else { return end }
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
            let steps = max(1, Int(min(2048, InkGeometry.distance(a, b) / 1.5)))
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

    private static func rmsDistance(_ points: [CGPoint], toPolygon corners: [CGPoint]) -> CGFloat {
        var total: CGFloat = 0
        for p in points {
            var best = CGFloat.greatestFiniteMagnitude
            for i in 0..<corners.count {
                let a = corners[i]
                let b = corners[(i + 1) % corners.count]
                best = min(best, InkGeometry.distance(from: p, toSegment: a, b))
            }
            total += best * best
        }
        return sqrt(total / CGFloat(points.count))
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

        // Average the two opposite edge directions before imposing orthogonality.
        var angle = atan2(c[1].y - c[0].y + c[2].y - c[3].y, c[1].x - c[0].x + c[2].x - c[3].x)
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
