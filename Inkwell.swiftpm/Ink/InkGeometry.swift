import UIKit

/// Turns stroke points into a filled vector outline, and does the maths for erasing.
///
/// The outline is the union of discs swept along the stroke (a round nib), built from
/// trapezoids between consecutive points plus round caps and joints. Every sub-shape is
/// wound the same way, so the non-zero fill rule produces a clean union with no holes.
/// Live ink and saved ink use this exact function, so nothing shifts when you lift.
enum InkGeometry {

    /// Add a round joint when the direction turns more than ~15° between samples.
    private static let jointCosine: CGFloat = cos(0.26)

    // MARK: Nib

    static func radius(kind: InkKind, style: PenStyle, width: Float, pressure: CGFloat, direction: CGVector) -> CGFloat {
        let base = CGFloat(width) / 2
        let p = min(max(pressure, 0), 1)
        switch kind {
        case .highlighter:
            return base
        case .pencil:
            return base * (0.45 + 1.1 * p)
        case .pen:
            switch style {
            case .felt:
                return base
            case .ballpoint:
                return base * (0.55 + 0.9 * p)
            case .fountain:
                let length = hypot(direction.dx, direction.dy)
                var factor: CGFloat = 0.65
                if length > 0.0001 {
                    let angle = atan2(direction.dy, direction.dx)
                    factor = 0.3 + 0.7 * abs(sin(angle - .pi / 4))
                }
                return base * factor * (0.7 + 0.6 * p)
            }
        }
    }

    // MARK: Centre line

    private struct SpinePoint {
        var p: CGPoint
        var pressure: CGFloat
    }

    /// Light smoothing: quadratic curves through the midpoints of the samples.
    /// It never lags behind the Pencil and only the last tiny segment can still change.
    private static func spine(_ points: [InkPoint]) -> [SpinePoint] {
        let n = points.count
        if n <= 2 {
            return points.map { SpinePoint(p: $0.location, pressure: CGFloat($0.pressure)) }
        }

        let pts = points.map { $0.location }
        let prs = points.map { CGFloat($0.pressure) }
        var out: [SpinePoint] = []
        out.reserveCapacity(n * 2)

        out.append(SpinePoint(p: pts[0], pressure: prs[0]))
        var previousMid = midpoint(pts[0], pts[1])
        var previousMidPressure = (prs[0] + prs[1]) / 2
        out.append(SpinePoint(p: previousMid, pressure: previousMidPressure))

        for i in 1..<(n - 1) {
            let mid = midpoint(pts[i], pts[i + 1])
            let midPressure = (prs[i] + prs[i + 1]) / 2
            let length = distance(previousMid, pts[i]) + distance(pts[i], mid)
            let steps = max(1, min(8, Int(length / 1.5)))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                let a = (1 - t) * (1 - t)
                let b = 2 * (1 - t) * t
                let c = t * t
                let point = CGPoint(
                    x: a * previousMid.x + b * pts[i].x + c * mid.x,
                    y: a * previousMid.y + b * pts[i].y + c * mid.y
                )
                out.append(SpinePoint(p: point, pressure: a * previousMidPressure + b * prs[i] + c * midPressure))
            }
            previousMid = mid
            previousMidPressure = midPressure
        }
        out.append(SpinePoint(p: pts[n - 1], pressure: prs[n - 1]))

        // Drop zero-length steps (they have no direction).
        var cleaned: [SpinePoint] = [out[0]]
        cleaned.reserveCapacity(out.count)
        for point in out.dropFirst() where distance(point.p, cleaned[cleaned.count - 1].p) > 0.01 {
            cleaned.append(point)
        }
        return cleaned
    }

    // MARK: Outline

    static func path(for stroke: InkStroke) -> CGPath {
        path(points: stroke.points, kind: stroke.kind, style: stroke.style, width: stroke.width, shape: stroke.shape)
    }

    static func path(points: [InkPoint], kind: InkKind, style: PenStyle, width: Float, shape: InkShapeKind? = nil) -> CGPath {
        let path = CGMutablePath()
        guard !points.isEmpty else { return path }

        // Snapped geometry is already sampled on its exact outline. Smoothing it again
        // would bend polygon corners and create extra samples on every redraw.
        let spine = shape == nil ? self.spine(points) :
            points.map { SpinePoint(p: $0.location, pressure: CGFloat($0.pressure)) }
        let n = spine.count

        var radii = [CGFloat](repeating: 0, count: n)
        for j in 0..<n {
            let before = spine[max(j - 1, 0)].p
            let after = spine[min(j + 1, n - 1)].p
            let direction = CGVector(dx: after.x - before.x, dy: after.y - before.y)
            radii[j] = max(0.2, radius(kind: kind, style: style, width: width, pressure: spine[j].pressure, direction: direction))
        }

        addDisc(path, center: spine[0].p, radius: radii[0])
        guard n > 1 else { return path }

        var previousDirection: CGVector?
        for j in 1..<n {
            let p0 = spine[j - 1].p
            let p1 = spine[j].p
            let r0 = radii[j - 1]
            let r1 = radii[j]
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let length = hypot(dx, dy)
            guard length > 0.0001 else { continue }
            let ux = dx / length
            let uy = dy / length

            if let previous = previousDirection, previous.dx * ux + previous.dy * uy < jointCosine {
                addDisc(path, center: p0, radius: r0)
            }
            previousDirection = CGVector(dx: ux, dy: uy)

            if length <= abs(r0 - r1) {
                // One disc swallows the other: the bigger disc is the whole segment.
                addDisc(path, center: r0 > r1 ? p0 : p1, radius: max(r0, r1))
                continue
            }

            // Outer tangents of the two discs.
            let s = (r0 - r1) / length
            let c = sqrt(max(0, 1 - s * s))
            let nx = -uy
            let ny = ux
            let plusX = s * ux + c * nx
            let plusY = s * uy + c * ny
            let minusX = s * ux - c * nx
            let minusY = s * uy - c * ny

            path.move(to: CGPoint(x: p0.x + r0 * plusX, y: p0.y + r0 * plusY))
            path.addLine(to: CGPoint(x: p1.x + r1 * plusX, y: p1.y + r1 * plusY))
            path.addLine(to: CGPoint(x: p1.x + r1 * minusX, y: p1.y + r1 * minusY))
            path.addLine(to: CGPoint(x: p0.x + r0 * minusX, y: p0.y + r0 * minusY))
            path.closeSubpath()
        }

        addDisc(path, center: spine[n - 1].p, radius: radii[n - 1])
        return path
    }

    /// A full circle wound the same way as the trapezoids (negative angle sweep).
    private static func addDisc(_ path: CGMutablePath, center: CGPoint, radius: CGFloat) {
        path.move(to: CGPoint(x: center.x + radius, y: center.y))
        path.addRelativeArc(center: center, radius: radius, startAngle: 0, delta: -2 * .pi)
        path.closeSubpath()
    }

    // MARK: Basic maths

    static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0.000001 else { return distance(p, a) }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return distance(p, CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }

    static func pointBounds(_ stroke: InkStroke) -> CGRect {
        guard let first = stroke.points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in stroke.points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let pad = CGFloat(stroke.width)
        return CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
            .insetBy(dx: -pad, dy: -pad)
    }

    // MARK: Erasing

    static func intersects(_ stroke: InkStroke, center: CGPoint, radius: CGFloat) -> Bool {
        let reach = radius + CGFloat(stroke.width) * 0.6
        let pts = stroke.points
        guard let first = pts.first else { return false }
        if pts.count == 1 { return distance(center, first.location) <= reach }
        for i in 1..<pts.count where distance(from: center, toSegment: pts[i - 1].location, pts[i].location) <= reach {
            return true
        }
        return false
    }

    static func resampled(_ points: [InkPoint], spacing: CGFloat) -> [InkPoint] {
        guard points.count > 1 else { return points }
        var out: [InkPoint] = [points[0]]
        out.reserveCapacity(points.count * 2)
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            let gap = distance(a.location, b.location)
            if gap > spacing {
                let steps = Int(gap / spacing)
                for s in 1...steps {
                    let t = CGFloat(s) / CGFloat(steps + 1)
                    out.append(InkPoint(
                        x: a.x + Float(t) * (b.x - a.x),
                        y: a.y + Float(t) * (b.y - a.y),
                        pressure: a.pressure + Float(t) * (b.pressure - a.pressure)
                    ))
                }
            }
            out.append(b)
        }
        return out
    }

    /// Partial eraser: cuts the stroke where the eraser touches it.
    /// Returns nil when the stroke wasn't touched, otherwise the remaining pieces.
    static func erase(_ stroke: InkStroke, center: CGPoint, radius: CGFloat) -> [InkStroke]? {
        let reach = radius + CGFloat(stroke.width) * 0.35
        let pts = resampled(stroke.points, spacing: max(0.4, radius * 0.3))
        var runs: [[InkPoint]] = [[]]
        var touched = false
        for p in pts {
            if distance(p.location, center) <= reach {
                touched = true
                if !(runs.last?.isEmpty ?? true) { runs.append([]) }
            } else {
                runs[runs.count - 1].append(p)
            }
        }
        guard touched else { return nil }
        return runs.filter { $0.count >= 2 }.map { run in
            InkStroke(id: UUID(), kind: stroke.kind, style: stroke.style, color: stroke.color, width: stroke.width,
                      points: run, time: stroke.time, duration: stroke.duration, link: stroke.link)
        }
    }

    // MARK: Rendering into a CGContext (export, thumbnails)

    static func draw(_ strokes: [InkStroke], in cg: CGContext) {
        for underInk in [true, false] {
            for stroke in strokes where (stroke.kind == .highlighter) == underInk {
                cg.addPath(path(for: stroke))
                cg.setFillColor(stroke.uiColor.cgColor)
                cg.fillPath()
            }
        }
    }
}
