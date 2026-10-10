import Foundation
import CoreGraphics

/// Notability's newer .ntb files. Notability 16 writes one next to each .note in a backup (and
/// sometimes only the .ntb): a ZIP of `version`, `manifest.json`, `thumbnail.png`, `noteBundle`
/// and the note's PDFs and pictures (files named by their hash). `noteBundle` is a FlatBuffers
/// buffer holding the note as a list of records (its settings, each stroke, each line…). Its
/// schema isn't published; the layout read here is the one the open-source sempere project
/// worked out and checked against hundreds of real notes (docs/import-notability.md, ".ntb
/// format"). This is Inkwell's own reader of that layout.
///
/// Points are page coordinates in Notability's units: x from the page's left edge, y from the
/// top of the record's page.
enum NotabilityBundle {
    struct Stroke {
        var page: Int
        /// The start point, then (control, control, end) for each segment; or plain points.
        var points: [CGPoint]
        /// The width multiplier at each on-curve point.
        var widths: [Float]
        var width: Double
        var rgba: (UInt8, UInt8, UInt8, UInt8)
        var highlighter: Bool
        var bezier: Bool
    }

    /// A PDF or picture the note shows: the file names its record holds, and where it goes.
    struct Attachment {
        var names: [String] = []
        var page: Int?
        var rect: CGRect?
        /// The record's 8-byte (x, y) fields in field order: an origin, then maybe a size.
        var pairs: [CGPoint] = []
    }

    struct Contents {
        var title: String?
        var created: Date?
        /// The newest writing (ink, shapes, attachments, erasing), else the newest change.
        var modified: Date?
        var pageSize: CGSize?
        /// 0 lines, 1 dots, 2 grid; nil blank.
        var pattern: Int?
        var spacing: Double?
        var strokes: [Stroke] = []
        var pdfs: [Attachment] = []
        var pictures: [Attachment] = []
        var unreadStrokes = 0
        var unreadShapes = 0
    }

    private enum Record: UInt8 {
        case document = 1, pdf = 2, stroke = 15, shape = 18, media = 22, erase = 25
    }

    /// Records that are you writing in the note.
    private static let writing = Set([Record.pdf, .stroke, .shape, .media, .erase].map(\.rawValue))

    /// Geometry decoded per byte of bundle at most: records can share one payload, so a small
    /// damaged file could otherwise decode into gigabytes of points.
    private static let budgetFactor = 4
    private static let maxCoordinate = 1e7
    private static let maxPage = 2_000

    /// The note's name and dates, without reading its ink.
    static func info(_ data: Data) -> NotabilityInfo {
        var info = NotabilityInfo()
        info.isBundle = true
        if let contents = try? parse(data, ink: false) {
            info.title = contents.title
            info.created = contents.created
            info.modified = contents.modified
        }
        return info
    }

    static func parse(_ data: Data, ink: Bool = true) throws -> Contents {
        let fb = FlatBuffer(bytes: [UInt8](data))
        var budget = fb.bytes.count * budgetFactor + 65_536
        func spend(_ n: Int) throws {
            budget -= n
            guard budget >= 0 else { throw NotabilityNoteError.unreadable }
        }

        let root = try fb.root()
        guard let list = try fb.field(root, 6) else { throw NotabilityNoteError.unreadable }
        let records = try fb.tables(atVector: list)
        var contents = Contents()
        if let created = try fb.field(root, 4) {
            contents.created = date(try fb.i64(created))
        }

        // Erase records name the strokes and shapes they remove (bundles kept as a log; the
        // ones next to a .note are compacted and have none).
        var erased = Set<UInt64>()
        for record in records {
            guard let type = try fb.field(record, 4), try fb.u8(type) == Record.erase.rawValue,
                  let payloadField = try fb.field(record, 5),
                  let ids = try fb.field(try fb.table(atRef: payloadField), 0) else { continue }
            let (start, count) = try fb.vector(atRef: ids, elementSize: 8)
            try spend(8 * count)
            for i in 0..<count { erased.insert(try fb.recordID(start + 8 * i)) }
        }

        // The newest record is the last change; the newest ink, shape, attachment or erase is the
        // last time the note was written in (other records can change just from opening it).
        var newest: Int64?
        var newestWriting: Int64?
        for record in records {
            if !erased.isEmpty, let id = try fb.field(record, 0), erased.contains(try fb.recordID(id)) { continue }
            if let time = try fb.field(record, 1) {
                let ms = try fb.i64(time)
                newest = max(newest ?? ms, ms)
                if let kind = try fb.field(record, 4), Self.writing.contains(try fb.u8(kind)), Self.date(ms) != nil {
                    newestWriting = max(newestWriting ?? ms, ms)
                }
            }
            guard let typeField = try fb.field(record, 4), let type = Record(rawValue: try fb.u8(typeField)),
                  let payloadField = try fb.field(record, 5) else { continue }
            let payload = try fb.table(atRef: payloadField)
            switch type {
            case .document:
                try spend(64)
                if let names = try fb.field(payload, 0), let title = try fb.field(try fb.table(atRef: names), 0) {
                    let (start, count) = try fb.vector(atRef: title, elementSize: 1)
                    try spend(count)
                    contents.title = String(decoding: fb.bytes[start..<(start + count)], as: UTF8.self)
                }
                if let settings = try fb.field(payload, 1), let layoutField = try fb.field(try fb.table(atRef: settings), 0) {
                    let layout = try fb.table(atRef: layoutField)
                    if let size = try fb.field(layout, 3) {
                        contents.pageSize = CGSize(width: Double(try fb.f32(size)), height: Double(try fb.f32(size + 4)))
                    }
                    if let paperField = try fb.field(layout, 0) {
                        let paper = try fb.table(atRef: paperField)
                        contents.pattern = try fb.field(paper, 0).map { Int(try fb.u8($0)) }
                        contents.spacing = try fb.field(paper, 1).map { Double(try fb.f32($0)) }
                    } else {
                        contents.pattern = nil
                        contents.spacing = nil
                    }
                }
            case .stroke where ink:
                let page = try pageIndex(fb, payload)
                guard let origin = try fb.field(payload, 1), let geometry = try fb.field(payload, 9) else {
                    contents.unreadStrokes += 1
                    continue
                }
                let (start, count) = try fb.vector(atRef: geometry, elementSize: 1)
                try spend(count)
                let x0 = Double(try fb.f32(origin)), y0 = Double(try fb.f32(origin + 4))
                let width = try fb.field(payload, 8).map { Double(try fb.f32($0)) } ?? 1.4
                guard page < maxPage, x0.isFinite, y0.isFinite, width.isFinite, width > 0, width < 2_000,
                      let pieces = Self.pieces(fb.bytes[start..<(start + count)], x0: x0, y0: y0) else {
                    contents.unreadStrokes += 1
                    continue
                }
                let rgba = try fb.field(payload, 7).map { (try fb.u8($0), try fb.u8($0 + 1), try fb.u8($0 + 2), try fb.u8($0 + 3)) }
                    ?? (0, 0, 0, 255)
                let highlighter = try fb.field(payload, 4).map { try fb.u8($0) == 2 } ?? false
                for piece in pieces {
                    contents.strokes.append(Stroke(page: page, points: piece.points, widths: piece.widths, width: width,
                                                   rgba: rgba, highlighter: highlighter, bezier: true))
                }
            case .shape where ink:
                try spend(64)
                if let line = try line(fb, payload) {
                    contents.strokes.append(line)
                } else {
                    contents.unreadShapes += 1
                }
            case .pdf where ink:
                try spend(256)
                contents.pdfs.append(try attachment(fb, payload, spend: spend))
            case .media where ink:
                try spend(256)
                contents.pictures.append(try attachment(fb, payload, spend: spend))
            default:
                break
            }
        }
        contents.modified = newestWriting.flatMap { Self.date($0) } ?? newest.flatMap { Self.date($0) } ?? contents.created
        return contents
    }

    /// Milliseconds since 1970, when it's a date between 1970 and 2200.
    private static func date(_ ms: Int64) -> Date? {
        guard ms > 0, ms < 7_258_118_400_000 else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// The 0-based page of a stroke, shape or attachment: the third word of its field 0.
    private static func pageIndex(_ fb: FlatBuffer, _ payload: Int) throws -> Int {
        guard let header = try fb.field(payload, 0) else { return 0 }
        return Int(try fb.u32(header + 8))
    }

    /// A stroke's geometry: an 8-byte header (precision – 0 half floats, 1 float32 –, the node
    /// count, kind 3, zeros; four more zeros for float32), the first node, then for each further
    /// node a flags byte and the points: flags 0 is a curve (two control points and the end
    /// point), flags 3 a jump (only the point a new piece starts at; the eraser split the
    /// stroke there). Points are offsets from the stroke's origin. A node is the width
    /// multiplier and pen force (half floats) and two angle bytes.
    private static func pieces(_ geometry: ArraySlice<UInt8>, x0: Double, y0: Double) -> [(points: [CGPoint], widths: [Float])]? {
        let bytes = Array(geometry)
        guard bytes.count >= 14, bytes[0] <= 1, bytes[3] == 3 else { return nil }
        let wide = bytes[0] == 1
        let count = Int(bytes[1]) | Int(bytes[2]) << 8
        guard count >= 1 else { return nil }
        var position = wide ? 12 : 8

        func half(_ at: Int) -> Double { Double(NotabilityBundle.half(UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8)) }
        func float(_ at: Int) -> Double {
            Double(Float(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24))
        }
        func point() -> CGPoint? {
            let size = wide ? 8 : 4
            guard position + size <= bytes.count else { return nil }
            let dx = wide ? float(position) : half(position)
            let dy = wide ? float(position + 4) : half(position + 2)
            position += size
            let x = x0 + dx, y = y0 + dy
            guard x.isFinite, y.isFinite, abs(x) < maxCoordinate, abs(y) < maxCoordinate else { return nil }
            return CGPoint(x: x, y: y)
        }
        var pieces: [(points: [CGPoint], widths: [Float])] = []
        var current: (points: [CGPoint], widths: [Float]) = ([CGPoint(x: x0, y: y0)], [])
        func node() -> Bool {
            guard position + 6 <= bytes.count else { return false }
            let width = half(position)
            current.widths.append(width.isFinite ? Float(min(max(width, 0), 100)) : 1)
            position += 6
            return true
        }

        guard node() else { return nil }
        for _ in 1..<count {
            guard position < bytes.count else { return nil }
            let flags = bytes[position]
            position += 1
            switch flags {
            case 0:
                guard let c1 = point(), let c2 = point(), let end = point() else { return nil }
                current.points += [c1, c2, end]
            case 3:
                guard let start = point() else { return nil }
                pieces.append(current)
                current = ([start], [])
            default:
                return nil
            }
            guard node() else { return nil }
        }
        pieces.append(current)
        return position == bytes.count ? pieces : nil
    }

    /// IEEE half float.
    static func half(_ bits: UInt16) -> Float {
        let sign: Float = bits & 0x8000 == 0 ? 1 : -1
        let exponent = Int(bits >> 10 & 0x1F)
        let fraction = Float(bits & 0x3FF)
        switch exponent {
        case 0: return sign * fraction * pow(2, -24)
        case 31: return fraction == 0 ? sign * .infinity : .nan
        default: return sign * (1 + fraction / 1024) * pow(2, Float(exponent - 15))
        }
    }

    /// A shape-tool line: origin (field 1), kind 1 (field 4), the end point as an offset
    /// (field 5 → field 3), colour (9), width (10). Other shapes aren't decoded.
    private static func line(_ fb: FlatBuffer, _ payload: Int) throws -> Stroke? {
        guard let kind = try fb.field(payload, 4), try fb.u8(kind) == 1,
              let origin = try fb.field(payload, 1), let shape = try fb.field(payload, 5),
              let end = try fb.field(try fb.table(atRef: shape), 3) else { return nil }
        let a = CGPoint(x: Double(try fb.f32(origin)), y: Double(try fb.f32(origin + 4)))
        let b = CGPoint(x: a.x + CGFloat(try fb.f32(end)), y: a.y + CGFloat(try fb.f32(end + 4)))
        let width = try fb.field(payload, 10).map { Double(try fb.f32($0)) } ?? 1.4
        let page = try pageIndex(fb, payload)
        guard page < maxPage, [a.x, a.y, b.x, b.y].allSatisfy({ $0.isFinite && abs($0) < maxCoordinate }),
              width.isFinite, width > 0, width < 2_000 else { return nil }
        let rgba = try fb.field(payload, 9).map { (try fb.u8($0), try fb.u8($0 + 1), try fb.u8($0 + 2), try fb.u8($0 + 3)) }
            ?? (0, 0, 0, 255)
        return Stroke(page: page, points: [a, b], widths: [1, 1], width: width, rgba: rgba, highlighter: false, bezier: false)
    }

    // MARK: Attachments

    /// A PDF (2) or media (22) record, read without a schema: the file is any string or byte
    /// list reachable from the record (three tables deep) holding a hash-named file, or the
    /// hash itself stored as raw bytes; its page is the third word of a 12-byte field 0 (as on
    /// strokes); its place a 16-byte rectangle (x, y, w, h), else 8-byte points and sizes.
    private static func attachment(_ fb: FlatBuffer, _ payload: Int, spend: (Int) throws -> Void) throws -> Attachment {
        var item = Attachment()
        let fields = (try? fb.inlineFields(payload)) ?? []
        // At most 64 tables and 1 KB per name are looked at; records can share one payload,
        // so what was read is charged to the bundle's budget.
        var visited = 0
        var cost = 0
        func walk(_ table: Int, depth: Int) {
            guard depth <= 3, visited < 64, let list = try? fb.inlineFields(table) else { return }
            visited += 1
            cost += 16 * list.count
            for field in list where field.size == 4 {
                guard let target = try? fb.ref(field.position) else { continue }
                if let vector = try? fb.vector(atRef: field.position, elementSize: 1), vector.count > 0, vector.count <= 1024 {
                    cost += vector.count
                    if let name = name(in: Array(fb.bytes[vector.start..<(vector.start + vector.count)])), !item.names.contains(name) {
                        item.names.append(name)
                    }
                }
                if depth < 3, (try? fb.table(target)) != nil { walk(target, depth: depth + 1) }
            }
        }
        walk(payload, depth: 0)
        try spend(cost)
        // Notability 16 keeps the hash inline (the 64 bytes of a SHA-512, padded).
        for field in fields {
            for size in [32, 64] where field.size >= size && field.size < size + 8 {
                try spend(size)
                if let name = name(in: Array(fb.bytes[field.position..<(field.position + size)])), !item.names.contains(name) {
                    item.names.append(name)
                }
            }
        }
        for field in fields {
            switch field.size {
            case 12 where field.index == 0:
                let page = Int(try fb.u32(field.position + 8))
                if page < maxPage { item.page = page }
            case 16:
                let v = try (0..<4).map { Double(try fb.f32(field.position + 4 * $0)) }
                if item.rect == nil, v.allSatisfy({ $0.isFinite && abs($0) < maxCoordinate }) {
                    item.rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
                }
            case 8:
                let x = Double(try fb.f32(field.position)), y = Double(try fb.f32(field.position + 4))
                if x.isFinite, y.isFinite, abs(x) < maxCoordinate, abs(y) < maxCoordinate {
                    item.pairs.append(CGPoint(x: x, y: y))
                }
            default:
                break
            }
        }
        return item
    }

    private static func isHex(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || ((c | 0x20) >= 0x61 && (c | 0x20) <= 0x66)
    }

    /// A file of the bundle that holds a PDF or picture: `<64 or 128 hex digits>.<ext>`.
    static func isAttachmentName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 64 || parts[0].count == 128, parts[0].utf8.allSatisfy(isHex),
              (1...5).contains(parts[1].count), parts[1].allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        return true
    }

    /// A file name (or just its hash) found in a record's bytes.
    private static func name(in bytes: [UInt8]) -> String? {
        if bytes.count == 32 || bytes.count == 64, !bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        for digits in [128, 64] where bytes.count >= digits && bytes.prefix(digits).allSatisfy(isHex) {
            let text = String(decoding: bytes, as: UTF8.self)
            return isAttachmentName(text) ? text : String(text.prefix(digits)).lowercased()
        }
        return nil
    }

    static func isPDF(_ file: String) -> Bool { (file as NSString).pathExtension.lowercased() == "pdf" }

    static func isPicture(_ file: String) -> Bool {
        ["jpeg", "jpg", "png", "heic", "heif", "gif", "tif", "tiff", "webp"].contains((file as NSString).pathExtension.lowercased())
    }

    /// The bundle's PDFs and pictures (at the top or, in Notability 16, under assets/), sorted.
    static func attachmentFiles(_ files: [String]) -> [String] {
        files.filter { file in
            let parts = file.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 1 || (parts.count == 2 && parts[0] == "assets") else { return false }
            return isAttachmentName(String(parts[parts.count - 1]))
        }.sorted()
    }

    /// The bundle file a record names: the whole name, else a file with that hash and the
    /// record's kind.
    static func file(for item: Attachment, pdf: Bool, in files: [String]) -> String? {
        for name in item.names {
            if let file = files.first(where: { ($0 as NSString).lastPathComponent == name }) { return file }
        }
        for name in item.names {
            let hash = String(name.split(separator: ".").first ?? Substring(name)).lowercased()
            if let file = files.first(where: { file in
                let last = (file as NSString).lastPathComponent.lowercased()
                return last.hasPrefix(hash + ".") && (pdf ? isPDF(last) : isPicture(last))
            }) { return file }
        }
        return nil
    }
}

/// A bounds-checked look into a FlatBuffers buffer by field number (there's no schema).
private struct FlatBuffer {
    let bytes: [UInt8]

    private func check(_ position: Int, _ size: Int) throws {
        guard position >= 0, size >= 0, position <= bytes.count - size else { throw NotabilityNoteError.unreadable }
    }

    func u8(_ p: Int) throws -> UInt8 {
        try check(p, 1)
        return bytes[p]
    }

    func u16(_ p: Int) throws -> Int {
        try check(p, 2)
        return Int(bytes[p]) | Int(bytes[p + 1]) << 8
    }

    func u32(_ p: Int) throws -> UInt32 {
        try check(p, 4)
        return UInt32(bytes[p]) | UInt32(bytes[p + 1]) << 8 | UInt32(bytes[p + 2]) << 16 | UInt32(bytes[p + 3]) << 24
    }

    func i32(_ p: Int) throws -> Int { Int(Int32(bitPattern: try u32(p))) }
    func i64(_ p: Int) throws -> Int64 { Int64(bitPattern: UInt64(try u32(p)) | UInt64(try u32(p + 4)) << 32) }
    func f32(_ p: Int) throws -> Float { Float(bitPattern: try u32(p)) }

    /// A record's id: the (u32, u32) at `p` as one key.
    func recordID(_ p: Int) throws -> UInt64 { UInt64(try u32(p)) << 32 | UInt64(try u32(p + 4)) }

    func root() throws -> Int { try table(Int(try u32(0))) }

    /// Checks a table's position (its vtable must be in the buffer).
    func table(_ t: Int) throws -> Int {
        let vtable = t - (try i32(t))
        let size = try u16(vtable)
        guard size >= 4, size % 2 == 0 else { throw NotabilityNoteError.unreadable }
        try check(vtable, size)
        return t
    }

    /// Where field `index` of the table at `t` is, or nil when it isn't stored.
    func field(_ t: Int, _ index: Int) throws -> Int? {
        let vtable = t - (try i32(t))
        let size = try u16(vtable)
        let slot = 4 + 2 * index
        guard slot + 2 <= size else { return nil }
        let offset = try u16(vtable + slot)
        guard offset != 0 else { return nil }
        guard offset < (try u16(vtable + 2)) else { throw NotabilityNoteError.unreadable }
        return t + offset
    }

    /// The fields stored in the table at `t`, each with its size: a field ends where the next
    /// one starts (all there is, without a schema, to tell a reference from a struct).
    func inlineFields(_ t: Int) throws -> [(index: Int, position: Int, size: Int)] {
        let vtable = t - (try i32(t))
        let vtableSize = try u16(vtable)
        let tableSize = try u16(vtable + 2)
        var offsets: [(index: Int, offset: Int)] = []
        var index = 0
        while 4 + 2 * index + 2 <= vtableSize, index < 64 {
            let offset = try u16(vtable + 4 + 2 * index)
            if offset != 0, offset < tableSize { offsets.append((index, offset)) }
            index += 1
        }
        offsets.sort { $0.offset < $1.offset }
        var fields: [(index: Int, position: Int, size: Int)] = []
        for (k, entry) in offsets.enumerated() {
            let end = k + 1 < offsets.count ? offsets[k + 1].offset : tableSize
            let size = end - entry.offset
            guard size > 0 else { continue }
            try check(t + entry.offset, size)
            fields.append((entry.index, t + entry.offset, size))
        }
        return fields.sorted { $0.index < $1.index }
    }

    /// Follows the reference stored at `p`.
    func ref(_ p: Int) throws -> Int {
        let target = p + Int(try u32(p))
        try check(target, 4)
        return target
    }

    func table(atRef p: Int) throws -> Int { try table(ref(p)) }

    /// The first element and count of the vector referenced at `p`.
    func vector(atRef p: Int, elementSize: Int) throws -> (start: Int, count: Int) {
        let v = try ref(p)
        let count = Int(try u32(v))
        guard count <= (bytes.count - v - 4) / max(elementSize, 1) else { throw NotabilityNoteError.unreadable }
        return (v + 4, count)
    }

    func tables(atVector p: Int) throws -> [Int] {
        let (start, count) = try vector(atRef: p, elementSize: 4)
        return try (0..<count).map { try table(atRef: start + 4 * $0) }
    }
}
