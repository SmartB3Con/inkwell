import UIKit
import PencilKit

// MARK: - Stroke model (vector ink)

enum InkKind: UInt8 {
    case pen = 0
    case pencil = 1
    case highlighter = 2

    /// Colours are stored opaque; the kind decides how see-through the ink is.
    var opacity: CGFloat {
        switch self {
        case .pen: return 1
        case .pencil: return 0.88
        case .highlighter: return 0.38
        }
    }
}

enum PenStyle: UInt8, CaseIterable, Identifiable {
    case ballpoint = 0
    case fountain = 1
    case felt = 2

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .ballpoint: return "Ballpoint"
        case .fountain: return "Fountain"
        case .felt: return "Felt Tip"
        }
    }
}

struct InkPoint: Equatable {
    var x: Float
    var y: Float
    var pressure: Float

    init(x: Float, y: Float, pressure: Float) {
        self.x = x
        self.y = y
        self.pressure = pressure
    }

    init(_ point: CGPoint, pressure: Float) {
        self.x = Float(point.x)
        self.y = Float(point.y)
        self.pressure = pressure
    }

    var location: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
}

/// One stroke, stored as the points the Pencil actually reported (in page points).
/// The outline is rebuilt from these points the same way every time, so ink never
/// changes shape after you lift the Pencil.
struct InkStroke: Identifiable, Equatable {
    var id: UUID
    var kind: InkKind
    var style: PenStyle
    var color: UInt32      // 0xRRGGBB
    var width: Float       // nominal diameter in page points
    var points: [InkPoint]

    var uiColor: UIColor {
        InkColor.uiColor(color).withAlphaComponent(kind.opacity)
    }

    func transformed(by transform: CGAffineTransform, widthScale: CGFloat = 1, newID: Bool = false) -> InkStroke {
        var copy = self
        if newID { copy.id = UUID() }
        copy.width = width * Float(widthScale)
        copy.points = points.map { InkPoint($0.location.applying(transform), pressure: $0.pressure) }
        return copy
    }
}

enum InkColor {
    static func rgb(hex: String) -> UInt32 {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        return UInt32(value & 0xFFFFFF)
    }

    static func hex(_ rgb: UInt32) -> String {
        String(format: "%06X", rgb)
    }

    static func uiColor(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Binary format (.ink)

private struct ByteWriter {
    var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) {
        bytes.append(value)
    }

    mutating func u32(_ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func f32(_ value: Float) {
        u32(value.bitPattern)
    }

    mutating func uuid(_ id: UUID) {
        let u = id.uuid
        bytes.append(contentsOf: [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7,
                                  u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15])
    }
}

private struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    var remaining: Int { bytes.count - offset }

    mutating func u8() -> UInt8? {
        guard offset + 1 <= bytes.count else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u32() -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        let b = bytes
        let o = offset
        offset += 4
        return UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    mutating func f32() -> Float? {
        guard let bits = u32() else { return nil }
        return Float(bitPattern: bits)
    }

    mutating func uuid() -> UUID? {
        guard offset + 16 <= bytes.count else { return nil }
        let b = bytes
        let o = offset
        offset += 16
        let value: uuid_t = (b[o], b[o + 1], b[o + 2], b[o + 3], b[o + 4], b[o + 5], b[o + 6], b[o + 7],
                             b[o + 8], b[o + 9], b[o + 10], b[o + 11], b[o + 12], b[o + 13], b[o + 14], b[o + 15])
        return UUID(uuid: value)
    }
}

enum InkCodec {
    private static let magic: [UInt8] = Array("INK1".utf8)

    static func encode(_ strokes: [InkStroke]) -> Data {
        var writer = ByteWriter()
        writer.bytes.reserveCapacity(16 + strokes.reduce(0) { $0 + 36 + $1.points.count * 12 })
        writer.bytes.append(contentsOf: magic)
        writer.u32(UInt32(strokes.count))
        for stroke in strokes {
            writer.uuid(stroke.id)
            writer.u8(stroke.kind.rawValue)
            writer.u8(stroke.style.rawValue)
            writer.u8(0)
            writer.u8(0)
            writer.u32(stroke.color)
            writer.f32(stroke.width)
            writer.u32(UInt32(stroke.points.count))
            for point in stroke.points {
                writer.f32(point.x)
                writer.f32(point.y)
                writer.f32(point.pressure)
            }
        }
        return Data(writer.bytes)
    }

    static func decode(_ data: Data) -> [InkStroke]? {
        var reader = ByteReader(bytes: [UInt8](data))
        guard reader.remaining >= 8 else { return nil }
        for byte in magic {
            guard reader.u8() == byte else { return nil }
        }
        guard let count = reader.u32() else { return nil }

        var strokes: [InkStroke] = []
        strokes.reserveCapacity(Int(min(count, 100_000)))
        for _ in 0..<count {
            guard let id = reader.uuid(),
                  let kindRaw = reader.u8(),
                  let styleRaw = reader.u8(),
                  reader.u8() != nil,
                  reader.u8() != nil,
                  let color = reader.u32(),
                  let width = reader.f32(),
                  let pointCount = reader.u32(),
                  Int(pointCount) * 12 <= reader.remaining else { return nil }

            var points: [InkPoint] = []
            points.reserveCapacity(Int(pointCount))
            for _ in 0..<pointCount {
                guard let x = reader.f32(), let y = reader.f32(), let p = reader.f32() else { return nil }
                points.append(InkPoint(x: x, y: y, pressure: p))
            }
            strokes.append(InkStroke(
                id: id,
                kind: InkKind(rawValue: kindRaw) ?? .pen,
                style: PenStyle(rawValue: styleRaw) ?? .ballpoint,
                color: color,
                width: width,
                points: points
            ))
        }
        return strokes
    }
}

// MARK: - Storage (+ migration from the old PencilKit drawings)

enum InkStorage {
    static func load(pageID: UUID, paths: NotePaths) -> [InkStroke] {
        if let data = try? Data(contentsOf: paths.ink(pageID)), let strokes = InkCodec.decode(data) {
            return strokes
        }
        if let data = try? Data(contentsOf: paths.drawing(pageID)), let drawing = try? PKDrawing(data: data) {
            return migrate(drawing)
        }
        return []
    }

    static func loadAll(meta: NoteMeta, paths: NotePaths) -> [UUID: [InkStroke]] {
        var result: [UUID: [InkStroke]] = [:]
        for info in meta.pages {
            result[info.id] = load(pageID: info.id, paths: paths)
        }
        return result
    }

    static func save(_ strokes: [InkStroke], pageID: UUID, paths: NotePaths) {
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.inkDir, withIntermediateDirectories: true)
        let url = paths.ink(pageID)
        if strokes.isEmpty {
            try? fm.removeItem(at: url)
        } else {
            try? InkCodec.encode(strokes).write(to: url, options: .atomic)
        }
        // The legacy PencilKit file has now been converted.
        try? fm.removeItem(at: paths.drawing(pageID))
    }

    /// Converts a PencilKit drawing from the first version of the app into vector ink.
    static func migrate(_ drawing: PKDrawing) -> [InkStroke] {
        var result: [InkStroke] = []
        for stroke in drawing.strokes {
            let kind: InkKind
            if stroke.ink.inkType == .marker {
                kind = .highlighter
            } else if stroke.ink.inkType == .pencil {
                kind = .pencil
            } else {
                kind = .pen
            }

            var points: [InkPoint] = []
            var widthTotal: CGFloat = 0
            for point in stroke.path.interpolatedPoints(by: .distance(2)) {
                let location = point.location.applying(stroke.transform)
                points.append(InkPoint(location, pressure: 0.5))
                widthTotal += point.size.width
            }
            guard !points.isEmpty else { continue }

            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            let rgb = (UInt32(max(0, min(255, red * 255))) << 16)
                | (UInt32(max(0, min(255, green * 255))) << 8)
                | UInt32(max(0, min(255, blue * 255)))

            result.append(InkStroke(
                id: UUID(),
                kind: kind,
                style: .ballpoint,
                color: rgb,
                width: Float(max(0.5, widthTotal / CGFloat(points.count))),
                points: points
            ))
        }
        return result
    }
}
