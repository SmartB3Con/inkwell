import Foundation
import UIKit
import PDFKit
import Compression

// Reads Notability's own .note files: a ZIP holding Session.plist (the note, a keyed archive),
// metadata.plist (name, subject, dates, Notability's id for the note), PDFs/ and Images/.
// The layout facts come from the community write-ups of the format (gnnote's
// docs/notability-format.md, MIT; NotabilityConverter's docs, MIT; inkvault's import notes).

// MARK: - ZIP

/// The files of a ZIP archive (stored or deflated entries, ZIP64 sizes).
struct ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localOffset: Int
    }

    private let data: Data
    private(set) var entries: [String: Entry] = [:]

    var names: [String] { Array(entries.keys) }

    init?(data: Data) {
        self.data = data
        let count = data.count
        guard count >= 22 else { return nil }

        // End of central directory: the last "PK\5\6" within the final 64 KB.
        var eocd = -1
        var position = count - 22
        let lowest = max(0, count - 22 - 65_535)
        while position >= lowest {
            if u32(position) == 0x0605_4b50 { eocd = position; break }
            position -= 1
        }
        guard eocd >= 0 else { return nil }

        var total = Int(u16(eocd + 10))
        var directorySize = Int(u32(eocd + 12))
        var directoryOffset = Int(u32(eocd + 16))
        if eocd >= 20, u32(eocd - 20) == 0x0706_4b50 {
            let record = Int(clamping: u64(eocd - 20 + 8))
            if record >= 0, record + 56 <= count, u32(record) == 0x0606_4b50 {
                total = Int(clamping: u64(record + 32))
                directorySize = Int(clamping: u64(record + 40))
                directoryOffset = Int(clamping: u64(record + 48))
            }
        }
        guard directoryOffset >= 0, directorySize >= 0, directoryOffset <= count - directorySize else { return nil }

        var p = directoryOffset
        for _ in 0..<min(total, 1_000_000) {
            guard p + 46 <= count, u32(p) == 0x0201_4b50 else { break }
            let method = u16(p + 10)
            var compressed = Int(u32(p + 20))
            var size = Int(u32(p + 24))
            let nameLength = Int(u16(p + 28))
            let extraLength = Int(u16(p + 30))
            let commentLength = Int(u16(p + 32))
            var offset = Int(u32(p + 42))
            guard p + 46 + nameLength + extraLength <= count else { break }

            var extra = p + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let id = u16(extra)
                let length = Int(u16(extra + 2))
                if id == 1 {
                    var q = extra + 4
                    if size == 0xFFFF_FFFF, q + 8 <= extraEnd { size = Int(clamping: u64(q)); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= extraEnd { compressed = Int(clamping: u64(q)); q += 8 }
                    if offset == 0xFFFF_FFFF, q + 8 <= extraEnd { offset = Int(clamping: u64(q)) }
                }
                extra += 4 + length
            }

            let nameBytes = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nameLength))
            let name = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: .isoLatin1) ?? ""
            if !name.isEmpty {
                entries[name] = Entry(name: name, method: method, compressedSize: compressed, size: size, localOffset: offset)
            }
            p += 46 + nameLength + extraLength + commentLength
        }
        guard !entries.isEmpty else { return nil }
    }

    /// The bytes of one file (nil when it's missing, damaged or bigger than `limit`).
    func read(_ name: String, limit: Int = 600_000_000) -> Data? {
        guard let entry = entries[name], entry.size <= limit, entry.compressedSize >= 0 else { return nil }
        let p = entry.localOffset
        guard p >= 0, p + 30 <= data.count, u32(p) == 0x0403_4b50 else { return nil }
        let start = p + 30 + Int(u16(p + 26)) + Int(u16(p + 28))
        guard start <= data.count - entry.compressedSize else { return nil }
        // DEFLATE can't expand more than about 1032 : 1.
        guard entry.method != 8 || entry.size <= max(entry.compressedSize, 1) * 1_100 else { return nil }
        let raw = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))
        switch entry.method {
        case 0:
            return raw
        case 8:
            return Self.inflate(raw, size: entry.size)
        default:
            return nil
        }
    }

    /// Raw DEFLATE (what ZIP uses) – Apple's COMPRESSION_ZLIB is exactly that.
    private static func inflate(_ raw: Data, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        guard !raw.isEmpty else { return nil }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            raw.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                      let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dst, size, src, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { return nil }
        return output
    }

    private func byte(_ i: Int) -> UInt8 { data[data.startIndex + i] }

    private func u16(_ i: Int) -> UInt16 {
        guard i >= 0, i + 2 <= data.count else { return 0 }
        return UInt16(byte(i)) | UInt16(byte(i + 1)) << 8
    }

    private func u32(_ i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= data.count else { return 0 }
        return UInt32(byte(i)) | UInt32(byte(i + 1)) << 8 | UInt32(byte(i + 2)) << 16 | UInt32(byte(i + 3)) << 24
    }

    private func u64(_ i: Int) -> UInt64 {
        UInt64(u32(i)) | UInt64(u32(i + 4)) << 32
    }
}

// MARK: - Property lists

/// A property list value. Keyed archives point between their objects with `uid`s.
enum PlistValue {
    case null
    case bool(Bool)
    case int(Int64)
    case real(Double)
    case date(Double)
    case data(Data)
    case string(String)
    case uid(Int)
    case array([PlistValue])
    case dict([String: PlistValue])
}

/// A small reader for binary property lists (`bplist00`) that keeps archive UIDs as they are.
/// XML plists go through Foundation.
enum PropertyListReader {
    static func parse(_ data: Data) -> PlistValue? {
        let bytes = [UInt8](data)
        if bytes.count >= 40, bytes.starts(with: Array("bplist00".utf8)) {
            var reader = BinaryReader(bytes: bytes)
            return reader.parse()
        }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return convert(object)
    }

    private static func convert(_ object: Any) -> PlistValue {
        switch object {
        case let value as String:
            return .string(value)
        case let value as Data:
            return .data(value)
        case let value as Date:
            return .date(value.timeIntervalSinceReferenceDate)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(value.boolValue) }
            if CFNumberIsFloatType(value as CFNumber) { return .real(value.doubleValue) }
            return .int(value.int64Value)
        case let value as [Any]:
            return .array(value.map(convert))
        case let value as [String: Any]:
            if value.count == 1, let uid = value["CF$UID"] as? Int { return .uid(uid) }
            return .dict(value.mapValues(convert))
        default:
            // CFKeyedArchiverUID prints as "<CFKeyedArchiverUID …>{value = 12}".
            let text = String(describing: object)
            if let range = text.range(of: "value = "),
               let end = text[range.upperBound...].firstIndex(of: "}"),
               let uid = Int(text[range.upperBound..<end]) {
                return .uid(uid)
            }
            return .null
        }
    }

    private struct BinaryReader {
        let bytes: [UInt8]
        var offsetSize = 0
        var refSize = 0
        var objectCount = 0
        var tableOffset = 0
        var cache: [Int: PlistValue] = [:]

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        func uint(_ at: Int, _ size: Int) -> Int? {
            guard size > 0, size <= 8, at >= 0, at + size <= bytes.count else { return nil }
            var value: UInt64 = 0
            for i in 0..<size { value = value << 8 | UInt64(bytes[at + i]) }
            return value > UInt64(Int.max) ? nil : Int(value)
        }

        func bits64(_ at: Int) -> UInt64? {
            guard at >= 0, at + 8 <= bytes.count else { return nil }
            var value: UInt64 = 0
            for i in 0..<8 { value = value << 8 | UInt64(bytes[at + i]) }
            return value
        }

        mutating func parse() -> PlistValue? {
            let trailer = bytes.count - 32
            offsetSize = Int(bytes[trailer + 6])
            refSize = Int(bytes[trailer + 7])
            guard let count = uint(trailer + 8, 8), let top = uint(trailer + 16, 8), let table = uint(trailer + 24, 8),
                  (1...8).contains(offsetSize), (1...8).contains(refSize),
                  count > 0, count < 50_000_000, top < count,
                  table >= 8, table <= trailer, count <= (trailer - table) / offsetSize else { return nil }
            objectCount = count
            tableOffset = table
            return object(top, depth: 0)
        }

        /// Element count and where the payload starts (counts ≥ 15 follow as an int object).
        func length(_ offset: Int, _ low: Int) -> (count: Int, start: Int)? {
            if low != 0x0F { return (low, offset + 1) }
            guard offset + 1 < bytes.count, bytes[offset + 1] >> 4 == 0x1 else { return nil }
            let size = 1 << Int(bytes[offset + 1] & 0x0F)
            guard size <= 8, let count = uint(offset + 2, size), count <= bytes.count else { return nil }
            return (count, offset + 2 + size)
        }

        mutating func object(_ index: Int, depth: Int) -> PlistValue? {
            if let cached = cache[index] { return cached }
            guard index >= 0, index < objectCount, depth < 256,
                  let offset = uint(tableOffset + index * offsetSize, offsetSize), offset < bytes.count else { return nil }
            let marker = bytes[offset]
            let low = Int(marker & 0x0F)
            var value: PlistValue?

            switch marker >> 4 {
            case 0x0:
                value = marker == 0x09 ? .bool(true) : (marker == 0x08 ? .bool(false) : .null)
            case 0x1:
                let size = 1 << low
                if size == 16 {
                    value = bits64(offset + 9).map { .int(Int64(bitPattern: $0)) }
                } else if size <= 8, offset + 1 + size <= bytes.count {
                    var raw: UInt64 = 0
                    for i in 0..<size { raw = raw << 8 | UInt64(bytes[offset + 1 + i]) }
                    value = .int(Int64(bitPattern: raw))
                }
            case 0x2:
                if low == 2, let raw = uint(offset + 1, 4) {
                    value = .real(Double(Float(bitPattern: UInt32(raw))))
                } else if low == 3, let raw = bits64(offset + 1) {
                    value = .real(Double(bitPattern: raw))
                }
            case 0x3:
                if let raw = bits64(offset + 1) { value = .date(Double(bitPattern: raw)) }
            case 0x4:
                if case let (count, start)? = length(offset, low), count >= 0, start + count <= bytes.count {
                    value = .data(Data(bytes[start..<(start + count)]))
                }
            case 0x5, 0x7:
                if case let (count, start)? = length(offset, low), count >= 0, start + count <= bytes.count {
                    value = .string(String(decoding: bytes[start..<(start + count)], as: UTF8.self))
                }
            case 0x6:
                if case let (count, start)? = length(offset, low), count >= 0, start + 2 * count <= bytes.count {
                    var units: [UInt16] = []
                    units.reserveCapacity(count)
                    for i in 0..<count { units.append(UInt16(bytes[start + 2 * i]) << 8 | UInt16(bytes[start + 2 * i + 1])) }
                    value = .string(String(decoding: units, as: UTF16.self))
                }
            case 0x8:
                if let uid = uint(offset + 1, low + 1) { value = .uid(uid) }
            case 0xA, 0xC:
                if case let (count, start)? = length(offset, low), count >= 0, start + count * refSize <= bytes.count {
                    var items: [PlistValue] = []
                    items.reserveCapacity(count)
                    for i in 0..<count {
                        guard let ref = uint(start + i * refSize, refSize) else { continue }
                        items.append(object(ref, depth: depth + 1) ?? .null)
                    }
                    value = .array(items)
                }
            case 0xD:
                if case let (count, start)? = length(offset, low), count >= 0, start + 2 * count * refSize <= bytes.count {
                    var items: [String: PlistValue] = [:]
                    for i in 0..<count {
                        guard let keyRef = uint(start + i * refSize, refSize),
                              let valueRef = uint(start + (count + i) * refSize, refSize) else { continue }
                        let key: String
                        switch object(keyRef, depth: depth + 1) {
                        case .string(let text)?: key = text
                        case .int(let number)?: key = String(number)
                        default: continue
                        }
                        items[key] = object(valueRef, depth: depth + 1) ?? .null
                    }
                    value = .dict(items)
                }
            default:
                value = nil
            }
            if let value = value { cache[index] = value }
            return value
        }
    }
}

/// An NSKeyedArchiver / GLKeyedArchiver object graph (also works on plain plists).
struct KeyedArchive {
    let objects: [PlistValue]
    let root: PlistValue?

    init?(data: Data) {
        guard let plist = PropertyListReader.parse(data) else { return nil }
        self.init(plist: plist)
    }

    init?(plist: PlistValue) {
        guard case .dict(let top) = plist, case .array(let objects)? = top["$objects"] else { return nil }
        self.objects = objects
        var reference: PlistValue?
        if case .dict(let entry)? = top["$top"] {
            reference = entry["root"] ?? entry["$0"] ?? entry.values.first
        }
        root = Self.follow(reference, in: objects)
    }

    /// A plain (non-keyed) plist, read with the same helpers.
    init(plain value: PlistValue) {
        objects = []
        root = value
    }

    private static func follow(_ value: PlistValue?, in objects: [PlistValue]) -> PlistValue? {
        guard var current = value else { return nil }
        var hops = 0
        while case .uid(let index) = current {
            guard index >= 0, index < objects.count, hops < 64 else { return nil }
            current = objects[index]
            hops += 1
        }
        switch current {
        case .null: return nil
        case .string(let text) where text == "$null": return nil
        default: return current
        }
    }

    func resolve(_ value: PlistValue?) -> PlistValue? {
        Self.follow(value, in: objects)
    }

    func get(_ value: PlistValue?, _ key: String) -> PlistValue? {
        guard case .dict(let entries)? = resolve(value) else { return nil }
        return resolve(entries[key])
    }

    func has(_ value: PlistValue?, _ key: String) -> Bool {
        get(value, key) != nil
    }

    func string(_ value: PlistValue?) -> String? {
        string(value, depth: 0)
    }

    private func string(_ value: PlistValue?, depth: Int) -> String? {
        switch resolve(value) {
        case .string(let text)?:
            return text
        case .data(let raw)?:
            return String(data: raw, encoding: .utf8)
        case .dict(let entries)?:
            if let bytes = entries["NS.bytes"] {
                switch resolve(bytes) {
                case .data(let raw)?: return String(decoding: raw, as: UTF8.self)
                case .string(let text)?: return text
                default: return nil
                }
            }
            if let inner = entries["NS.string"], depth < 8 { return string(inner, depth: depth + 1) }
            return nil
        default:
            return nil
        }
    }

    func number(_ value: PlistValue?) -> Double? {
        switch resolve(value) {
        case .int(let number)?: return Double(number)
        case .real(let number)?: return number
        case .bool(let flag)?: return flag ? 1 : 0
        case .string(let text)?: return Double(text.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    func int(_ value: PlistValue?) -> Int? {
        switch resolve(value) {
        case .int(let number)?: return Int(exactly: number)
        case .bool(let flag)?: return flag ? 1 : 0
        default:
            guard let number = number(value), number.isFinite, abs(number) < 9e15 else { return nil }
            return Int(number)
        }
    }

    func bool(_ value: PlistValue?) -> Bool {
        (number(value) ?? 0) != 0
    }

    func data(_ value: PlistValue?) -> Data? {
        switch resolve(value) {
        case .data(let raw)?: return raw
        case .dict(let entries)?:
            if case .data(let raw)? = resolve(entries["NS.data"]) { return raw }
            return nil
        default: return nil
        }
    }

    func date(_ value: PlistValue?) -> Date? {
        switch resolve(value) {
        case .date(let seconds)?: return Date(timeIntervalSinceReferenceDate: seconds)
        case .dict?:
            return number(get(value, "NS.time")).map { Date(timeIntervalSinceReferenceDate: $0) }
        default: return nil
        }
    }

    func className(_ value: PlistValue?) -> String? {
        string(get(get(value, "$class"), "$classname"))
    }

    /// NSArray in either encoding (NS.objects, or NS.object.0, NS.object.1, …), or a plain array.
    func array(_ value: PlistValue?) -> [PlistValue] {
        switch resolve(value) {
        case .array(let items)?:
            return items
        case .dict(let entries)?:
            if case .array(let items)? = resolve(entries["NS.objects"]) { return items }
            return Self.indexed(entries, prefix: "NS.object.")
        default:
            return []
        }
    }

    /// NSDictionary in either encoding, or a plain dictionary (or an object's own fields).
    func dictionary(_ value: PlistValue?) -> [String: PlistValue] {
        guard case .dict(let entries)? = resolve(value) else { return [:] }
        if case .array(let keys)? = resolve(entries["NS.keys"]), case .array(let values)? = resolve(entries["NS.objects"]) {
            var result: [String: PlistValue] = [:]
            for (key, item) in zip(keys, values) {
                if let name = keyName(key) { result[name] = item }
            }
            return result
        }
        let keys = Self.indexed(entries, prefix: "NS.key.")
        if !keys.isEmpty {
            let values = Self.indexed(entries, prefix: "NS.object.")
            var result: [String: PlistValue] = [:]
            for (key, item) in zip(keys, values) {
                if let name = keyName(key) { result[name] = item }
            }
            return result
        }
        return entries
    }

    private func keyName(_ key: PlistValue) -> String? {
        if let text = string(key) { return text }
        if case .int(let number)? = resolve(key) { return String(number) }
        return nil
    }

    private static func indexed(_ entries: [String: PlistValue], prefix: String) -> [PlistValue] {
        var found: [(Int, PlistValue)] = []
        for (key, item) in entries where key.hasPrefix(prefix) {
            if let index = Int(key.dropFirst(prefix.count)) { found.append((index, item)) }
        }
        return found.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}

// MARK: - Geometry strings and packed arrays

enum NotabilityParse {
    /// "{x, y}" → (x, y); also arrays [x, y] and {x: , y: } dictionaries.
    static func point(_ value: PlistValue?, _ archive: KeyedArchive) -> CGPoint? {
        func finite(_ x: Double, _ y: Double) -> CGPoint? {
            x.isFinite && y.isFinite && abs(x) < 1e9 && abs(y) < 1e9 ? CGPoint(x: x, y: y) : nil
        }
        switch archive.resolve(value) {
        case .string(let text)?:
            let numbers = self.numbers(text)
            return numbers.count == 2 ? finite(numbers[0], numbers[1]) : nil
        case .array(let items)?:
            let numbers = items.compactMap { archive.number($0) }
            return numbers.count >= 2 ? finite(numbers[0], numbers[1]) : nil
        case .dict?:
            if let x = archive.number(archive.get(value, "x")), let y = archive.number(archive.get(value, "y")) {
                return finite(x, y)
            }
            return nil
        default:
            return nil
        }
    }

    /// "{{x, y}, {w, h}}" → rect.
    static func rect(_ text: String?) -> CGRect? {
        guard let text = text else { return nil }
        let numbers = self.numbers(text)
        guard numbers.count == 4 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    static func numbers(_ text: String) -> [Double] {
        text.split(whereSeparator: { "{}[](), ".contains($0) }).compactMap { Double($0) }
    }

    static func floats(_ data: Data?) -> [Float] {
        guard let data = data, data.count >= 4 else { return [] }
        let bytes = [UInt8](data)
        var result: [Float] = []
        result.reserveCapacity(bytes.count / 4)
        var i = 0
        while i + 4 <= bytes.count {
            let bits = UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
            result.append(Float(bitPattern: bits))
            i += 4
        }
        return result
    }

    static func int32s(_ data: Data?) -> [Int] {
        guard let data = data, data.count >= 4 else { return [] }
        let bytes = [UInt8](data)
        var result: [Int] = []
        result.reserveCapacity(bytes.count / 4)
        var i = 0
        while i + 4 <= bytes.count {
            let bits = UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
            result.append(Int(Int32(bitPattern: bits)))
            i += 4
        }
        return result
    }

    /// "r,g,b,a" (0…1) → 0xRRGGBB.
    static func rgb(crossPlatform text: String?) -> UInt32? {
        guard let text = text else { return nil }
        let parts = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        return rgb(parts[0], parts[1], parts[2])
    }

    static func rgb(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        func byte(_ value: Double) -> UInt32 { UInt32(max(0, min(255, (value * 255).rounded()))) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }
}

// MARK: - The package

/// A .note file: a ZIP (or an unzipped package folder) with Session.plist somewhere inside.
/// Or a newer .ntb file, with a noteBundle inside instead (see NotabilityBundle).
final class NotabilityPackage {
    private let zip: ZipArchive?
    private let folder: URL?
    private let root: String
    private var lowercased: [String: String] = [:]
    /// An .ntb: the note is in `noteBundle`.
    let isBundle: Bool

    init?(url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            let fm = FileManager.default
            func holding(_ marker: String) -> URL? {
                if fm.fileExists(atPath: url.appendingPathComponent(marker).path) { return url }
                return ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                    .first { fm.fileExists(atPath: $0.appendingPathComponent(marker).path) }
            }
            if let base = holding("Session.plist") {
                folder = base
                isBundle = false
            } else if let base = holding("noteBundle") {
                folder = base
                isBundle = true
            } else {
                return nil
            }
            zip = nil
            root = ""
        } else {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let archive = ZipArchive(data: data) else { return nil }
            func shallowest(_ marker: String) -> String? {
                archive.names
                    .filter { ($0 == marker || $0.hasSuffix("/" + marker)) && !$0.hasPrefix("__MACOSX") }
                    .min { ($0.split(separator: "/").count, $0.count) < ($1.split(separator: "/").count, $1.count) }
            }
            if let session = shallowest("Session.plist") {
                root = String(session.dropLast("Session.plist".count))
                isBundle = false
            } else if let bundle = shallowest("noteBundle"), bundle.split(separator: "/").count <= 2 {
                root = String(bundle.dropLast("noteBundle".count))
                isBundle = true
            } else {
                return nil
            }
            zip = archive
            folder = nil
            for name in archive.names { lowercased[name.lowercased()] = name }
        }
    }

    /// The files in the note (top level and one folder down), relative to it.
    var fileNames: [String] {
        if let folder = folder {
            let fm = FileManager.default
            var names: [String] = []
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDirectory), isDirectory.boolValue {
                    names += ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path)) ?? []).map { name + "/" + $0 }
                } else {
                    names.append(name)
                }
            }
            return names
        }
        return (zip?.names ?? []).filter { $0.hasPrefix(root) && !$0.hasSuffix("/") }.map { String($0.dropFirst(root.count)) }
    }

    func read(_ relative: String) -> Data? {
        let trimmed = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
        if let folder = folder {
            return try? Data(contentsOf: folder.appendingPathComponent(trimmed), options: .mappedIfSafe)
        }
        guard let zip = zip else { return nil }
        let name = root + trimmed
        if let data = zip.read(name) { return data }
        if let other = lowercased[name.lowercased()] { return zip.read(other) }
        return nil
    }

    /// Whether the note holds a file in `directory` (e.g. "Recordings") with one of `extensions`.
    func hasFile(in directory: String, extensions: Set<String>) -> Bool {
        func matches(_ name: String) -> Bool {
            extensions.contains((name as NSString).pathExtension.lowercased())
        }
        if let folder = folder {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(directory).path)) ?? []
            return names.contains(where: matches)
        }
        let prefix = (root + directory + "/").lowercased()
        return lowercased.keys.contains { $0.hasPrefix(prefix) && matches($0) }
    }
}

// MARK: - The note

/// What's needed to tell copies of one note apart before reading all of it.
struct NotabilityInfo {
    var uuid: String?
    var title: String?
    var subject: String?
    var created: Date?
    var modified: Date?
    var hasRecording = false
    /// Read from an .ntb, which has no Notability id (copies are matched by creation time).
    var isBundle = false

    init() {}

    init(package: NotabilityPackage) {
        if package.isBundle {
            self = package.read("noteBundle").map { NotabilityBundle.info($0) } ?? NotabilityInfo()
            isBundle = true
            return
        }
        hasRecording = package.hasFile(in: "Recordings", extensions: ["m4a", "caf", "aac", "mp3", "wav", "aiff"])
        guard let data = package.read("metadata.plist"), let archive = KeyedArchive(data: data) else { return }
        let fields = archive.dictionary(archive.root)
        uuid = archive.string(fields["uuidKey"])?.uppercased()
        title = archive.string(fields["noteName"])
        if let subject = archive.string(fields["noteSubject"]), subject != "unsortedNotesKey", !subject.isEmpty {
            self.subject = subject
        }
        created = archive.date(fields["noteCreationDateKey"])
        modified = archive.date(fields["noteModifiedDateKey"])
        hasRecording = hasRecording || archive.bool(fields["noteHasRecordingKey"])
    }
}

/// A Notability note turned into Inkwell pages (page points, y down).
struct NotabilityNote {
    struct Page {
        var size: CGSize
        /// The PDF page underneath, or nil for Notability paper.
        var pdfPage: PDFPage?
        var strokes: [InkStroke] = []
        var images: [Picture] = []
        var texts: [TextBox] = []
    }

    struct Picture {
        var frame: CGRect
        var data: Data
    }

    struct TextBox {
        var frame: CGRect
        var text: String
        var fontSize: CGFloat
        var colorHex: String
    }

    var info: NotabilityInfo
    var title: String
    var paperStyle: PaperStyle
    var paperSpacing: CGFloat?
    var pages: [Page]
    var strokeCount = 0
    /// Things Inkwell can't show (recordings, maths, sticky notes).
    var leftOut: [String] = []
    /// The note's PDFs, kept open while their pages are copied.
    var documents: [PDFDocument] = []

    var hasContent: Bool {
        strokeCount > 0 || pages.contains { $0.pdfPage != nil || !$0.images.isEmpty || !$0.texts.isEmpty }
    }
}

enum NotabilityNoteError: LocalizedError {
    case unreadable

    var errorDescription: String? { "It isn't a Notability note Inkwell can read." }
}

enum NotabilityReader {
    private static let defaultWidth = 716.8
    private static let paperAspect = 21.0 / 16.0
    private static let maxPages = 2_000

    static func read(_ package: NotabilityPackage, info: NotabilityInfo, fallbackTitle: String) throws -> NotabilityNote {
        if package.isBundle {
            guard let data = package.read("noteBundle") else { throw NotabilityNoteError.unreadable }
            let contents = try NotabilityBundle.parse(data)
            var reader = Builder(archive: KeyedArchive(plain: .dict([:])), root: .dict([:]), package: package)
            return reader.build(bundle: contents, info: info, fallbackTitle: fallbackTitle)
        }
        guard let sessionData = package.read("Session.plist"), let archive = KeyedArchive(data: sessionData),
              let root = archive.root else { throw NotabilityNoteError.unreadable }
        var reader = Builder(archive: archive, root: root, package: package)
        return reader.build(info: info, fallbackTitle: fallbackTitle)
    }

    // MARK: Builder

    private struct Curve {
        var points: [CGPoint]      // document units
        var width: Double          // base width, document units
        var fractional: [Float]    // one per on-curve point
        var rgba: (UInt8, UInt8, UInt8, UInt8)
        var style: Int?
        var bezier: Bool
    }

    private struct Slot {
        var top: Double
        var height: Double
        var size: CGSize
        var pdfPage: PDFPage?
    }

    private struct Builder {
        let archive: KeyedArchive
        let root: PlistValue
        let package: NotabilityPackage
        var rich: PlistValue?
        var width = NotabilityReader.defaultWidth
        var paperHeight = NotabilityReader.defaultWidth * NotabilityReader.paperAspect
        var slots: [Slot] = []
        var leftOut: [String] = []
        var pdfs: [String: PDFDocument] = [:]
        var shapeCount = 0

        init(archive: KeyedArchive, root: PlistValue, package: NotabilityPackage) {
            self.archive = archive
            self.root = root
            self.package = package
            rich = archive.get(root, "richText")
        }

        var inset: Double { width / 38.4 }
        var paperSize: CGSize { CGSize(width: 612, height: (paperHeight * 612 / width).rounded(toPlaces: 2)) }

        mutating func build(info: NotabilityInfo, fallbackTitle: String) -> NotabilityNote {
            var title = info.title ?? ""
            if title.isEmpty { title = archive.string(archive.get(root, "name")) ?? "" }
            if title.isEmpty { title = fallbackTitle }

            let attributes = archive.get(archive.get(root, "NBNoteTakingSessionDocumentPaperLayoutModelKey"), "documentPaperAttributes")
            measurePage(attributes: attributes)
            layOutPages()
            let (style, spacing) = paper(attributes: attributes)

            // Ink and shapes.
            var curves: [Curve] = []
            if let hash = archive.get(archive.get(rich, "Handwriting Overlay"), "SpatialHash") {
                curves = collectCurves(archive, hash, depth: 0)
            }
            // Highlighters first, so they sit under the writing like in Notability.
            let ordered = curves.filter { isHighlighter($0) } + curves.filter { !isHighlighter($0) }

            var pieces: [(page: Int, stroke: InkStroke)] = []
            var lastPage = slots.count - 1
            for curve in ordered {
                for piece in strokes(from: curve) {
                    pieces.append(piece)
                    lastPage = max(lastPage, piece.page)
                }
            }

            // Pictures and text boxes.
            var pictures: [(page: Int, picture: NotabilityNote.Picture)] = []
            var boxes: [(page: Int, box: NotabilityNote.TextBox)] = []
            let media = archive.array(archive.get(rich, "mediaObjects"))
            for object in media.prefix(2_000) {
                let className = archive.className(object) ?? ""
                if className.hasSuffix("ImageMediaObject") {
                    if let placed = picture(object) {
                        pictures.append(placed)
                        lastPage = max(lastPage, placed.page)
                    }
                } else if className.hasSuffix("TextBlockMediaObject") {
                    if let placed = textBox(object) {
                        boxes.append(placed)
                        lastPage = max(lastPage, placed.page)
                    }
                } else if className.hasSuffix("MathMediaObject") {
                    note("typed maths")
                } else if className.hasSuffix("CanvasMediaObject") {
                    note("sticky notes")
                }
            }

            let pageCount = min(NotabilityReader.maxPages, max(1, slots.count, lastPage + 1))
            var pages: [NotabilityNote.Page] = (0..<pageCount).map { index in
                let slot = self.slot(index)
                return NotabilityNote.Page(size: slot.size, pdfPage: slot.pdfPage)
            }
            var strokeCount = 0
            for (page, stroke) in pieces where page < pageCount {
                pages[page].strokes.append(stroke)
                strokeCount += 1
            }
            for (page, picture) in pictures where page < pageCount {
                pages[page].images.append(picture)
            }
            for (page, box) in boxes where page < pageCount {
                pages[page].texts.append(box)
            }
            if !addFlowText(to: &pages) {
                note("the end of a very long typed text")
            }

            if info.hasRecording {
                note("audio recordings")
            }

            var result = NotabilityNote(info: info, title: title, paperStyle: style, paperSpacing: spacing, pages: pages)
            result.strokeCount = strokeCount
            result.leftOut = leftOut
            result.documents = Array(pdfs.values)
            return result
        }

        mutating func note(_ thing: String) {
            if !leftOut.contains(thing) { leftOut.append(thing) }
        }

        // MARK: .ntb

        /// An .ntb's records laid out like a .note: the same page sizes, PDF pages and ink.
        mutating func build(bundle: NotabilityBundle.Contents, info: NotabilityInfo, fallbackTitle: String) -> NotabilityNote {
            var title = bundle.title ?? info.title ?? ""
            if title.isEmpty { title = fallbackTitle }
            if let size = bundle.pageSize, size.width >= 16, size.width <= 100_000 {
                width = Double(size.width)
            }
            let aspect = bundle.pageSize.map { Double($0.height) / width } ?? NotabilityReader.paperAspect
            paperHeight = width * (aspect.isFinite && aspect > 1.0 / 16 && aspect < 16 ? aspect : NotabilityReader.paperAspect)

            // PDFs, in the order their records name them: one page each, from the first.
            let files = NotabilityBundle.attachmentFiles(package.fileNames)
            var pdfNames: [String] = []
            for item in bundle.pdfs {
                if let file = NotabilityBundle.file(for: item, pdf: true, in: files) {
                    if !pdfNames.contains(file) { pdfNames.append(file) }
                } else {
                    note("a PDF that was missing from the note")
                }
            }
            if pdfNames.isEmpty { pdfNames = files.filter(NotabilityBundle.isPDF) }
            var top = 0.0
            for name in pdfNames {
                guard let document = pdf(named: name) else { continue }
                for index in 0..<document.pageCount where slots.count < NotabilityReader.maxPages {
                    guard let page = document.page(at: index) else { continue }
                    let box = page.bounds(for: .cropBox)
                    let size = page.rotation % 180 != 0 ? CGSize(width: box.height, height: box.width) : box.size
                    guard size.width > 1, size.height > 1 else { continue }
                    let height = (width * Double(size.height / size.width)).rounded(.up)
                    slots.append(Slot(top: top, height: height, size: size, pdfPage: page))
                    top += height
                }
            }

            // Ink: page coordinates, so x moves by the inset and y down to the record's page.
            var pieces: [(page: Int, stroke: InkStroke)] = []
            var lastPage = slots.count - 1
            let ordered = bundle.strokes.filter(\.highlighter) + bundle.strokes.filter { !$0.highlighter }
            for item in ordered where item.page < NotabilityReader.maxPages {
                let pageTop = slot(item.page).top
                let curve = Curve(points: item.points.map { CGPoint(x: Double($0.x) - inset, y: Double($0.y) + pageTop) },
                                  width: item.width, fractional: item.widths, rgba: item.rgba,
                                  style: item.highlighter ? 4 : 3, bezier: item.bezier)
                for piece in strokes(from: curve) {
                    pieces.append(piece)
                    lastPage = max(lastPage, piece.page)
                }
            }
            if bundle.unreadStrokes > 0 { note("some ink strokes") }
            if bundle.unreadShapes > 0 { note("some shapes") }

            var pictures: [(page: Int, picture: NotabilityNote.Picture)] = []
            for item in bundle.pictures {
                if let placed = bundlePicture(item, files: files) {
                    pictures.append(placed)
                    lastPage = max(lastPage, placed.page)
                } else {
                    note("some pictures")
                }
            }

            let pageCount = min(NotabilityReader.maxPages, max(1, slots.count, lastPage + 1))
            var pages: [NotabilityNote.Page] = (0..<pageCount).map { index in
                let slot = self.slot(index)
                return NotabilityNote.Page(size: slot.size, pdfPage: slot.pdfPage)
            }
            var strokeCount = 0
            for (page, stroke) in pieces where page < pageCount {
                pages[page].strokes.append(stroke)
                strokeCount += 1
            }
            for (page, picture) in pictures where page < pageCount {
                pages[page].images.append(picture)
            }

            let style: PaperStyle
            switch bundle.pattern {
            case 0?: style = .lined
            case 1?: style = .dotted
            case 2?: style = .grid
            default: style = .blank
            }
            var spacing: CGFloat?
            if style != .blank, let pitch = bundle.spacing, pitch.isFinite, pitch > 0, pitch < width {
                spacing = CGFloat(max(6, min(120, pitch * 612 / width)))
            }

            var result = NotabilityNote(info: info, title: title, paperStyle: style, paperSpacing: spacing, pages: pages)
            result.strokeCount = strokeCount
            result.leftOut = leftOut
            result.documents = Array(pdfs.values)
            return result
        }

        /// A picture from an .ntb: placed by its record's rectangle, else its origin and size,
        /// else its origin at the picture's own size (no wider than the page).
        mutating func bundlePicture(_ item: NotabilityBundle.Attachment, files: [String]) -> (page: Int, picture: NotabilityNote.Picture)? {
            guard let file = NotabilityBundle.file(for: item, pdf: false, in: files),
                  let data = package.read(file), var image = UIImage(data: data) else { return nil }
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            guard pixels.isFinite, pixels <= 80_000_000 else { return nil }
            let rect: CGRect
            if let r = item.rect, r.width >= 1, r.height >= 1 {
                rect = r
            } else if item.pairs.count >= 2, item.pairs[1].x >= 1, item.pairs[1].y >= 1 {
                rect = CGRect(origin: item.pairs[0], size: CGSize(width: item.pairs[1].x, height: item.pairs[1].y))
            } else if let origin = item.pairs.first {
                let fit = max(0.05, min(1, (CGFloat(width) - origin.x) / max(image.size.width, 1)))
                rect = CGRect(origin: origin, size: CGSize(width: image.size.width * fit, height: image.size.height * fit))
            } else {
                return nil
            }
            let page = min(item.page ?? 0, NotabilityReader.maxPages - 1)
            let topLeft = toPage(CGPoint(x: Double(rect.minX) - inset, y: Double(rect.minY) + slot(page).top), page: page)
            let scale = CGFloat(self.scale(onPage: page))
            let frame = CGRect(origin: topLeft, size: limited(CGSize(width: rect.width * scale, height: rect.height * scale), onPage: page))
            var output = data
            if image.imageOrientation != .up {
                image = upright(image)
                output = encode(image) ?? data
            }
            return (page, NotabilityNote.Picture(frame: frame, data: output))
        }

        // MARK: Page geometry

        mutating func measurePage(attributes: PlistValue?) {
            let sizing = archive.string(archive.get(attributes, "paperSizingBehavior")) ?? ""
            let paper = (archive.string(archive.get(attributes, "paperSize")) ?? "").lowercased()

            var measured: Double?
            if let recorded = archive.number(archive.get(archive.get(rich, "reflowState"), "pageWidthInDocumentCoordsKey")),
               recorded.isFinite, recorded >= 16, recorded <= 100_000 {
                measured = recorded
            }
            if measured == nil, sizing.hasPrefix("lockedWidth:") {
                let parts = sizing.split(separator: ":")
                if parts.count > 1, let locked = Double(parts[1]), locked.isFinite, locked >= 16, locked <= 100_000 {
                    measured = locked
                }
            }
            width = measured ?? NotabilityReader.defaultWidth

            var aspect: Double?
            if paper.hasPrefix("custom:"), let ratio = Double(paper.dropFirst("custom:".count)), ratio > 1.0 / 16, ratio < 16 {
                aspect = 1 / ratio
            }
            if aspect == nil, sizing == "staticWidth", paper == "letter" {
                paperHeight = (width * 11 / 8.5).rounded(.down)
                return
            }
            if aspect == nil, !hasPDFPages() {
                aspect = thumbnailAspect()
            }
            paperHeight = width * (aspect ?? NotabilityReader.paperAspect)
        }

        func layoutEntries() -> [PlistValue] {
            var entries = archive.array(archive.get(rich, "pageLayoutArray"))
            if entries.isEmpty {
                entries = archive.array(archive.get(archive.get(root, "NBNoteTakingSessionDocumentPaperLayoutModelKey"), "pageLayoutArray"))
            }
            return entries
        }

        func pdfReference(_ entry: [String: PlistValue]) -> (file: String, page: Int)? {
            guard let number = archive.int(entry["kPageLayoutPDFPageNumberKey"]),
                  number >= 0, number != 0x7FFF_FFFF, number != Int(Int64.max), number < 1_000_000 else { return nil }
            let file = archive.string(entry["kPageLayoutPDFFileNameKey"])
                ?? archive.string(archive.get(entry["kPageLayoutPDFFileKey"], "pdfFileName"))
            guard let name = file, !name.isEmpty else { return nil }
            return (name, number)
        }

        func hasPDFPages() -> Bool {
            layoutEntries().contains { pdfReference(archive.dictionary($0)) != nil }
        }

        /// Notability's first-page thumbnail has the paper's shape (its height is rounded down).
        func thumbnailAspect() -> Double? {
            for name in ["thumb12x.png", "thumb8x.png", "thumb6x.png", "thumb4x.png", "thumb3x.png", "thumb2x.png", "thumb.png"] {
                guard let data = package.read(name), data.count >= 24 else { continue }
                let bytes = [UInt8](data.prefix(24))
                guard bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 else { continue }
                func be(_ i: Int) -> Double { Double(UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16 | UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3])) }
                let w = be(16), h = be(20)
                guard w >= 40, h > 0 else { continue }
                let standard: [Double] = [1.3125, 11.0 / 8.5, 8.5 / 11.0, 297.0 / 210.0, 210.0 / 297.0, 4.0 / 3.0, 0.75, 16.0 / 9.0, 9.0 / 16.0, 1.0]
                if let snapped = standard.first(where: { abs(h - w * $0) <= 2 }) { return snapped }
                let aspect = (h + 0.5) / w
                return aspect > 1.0 / 16 && aspect < 16 ? aspect : nil
            }
            return nil
        }

        mutating func layOutPages() {
            var entries = layoutEntries().map { archive.dictionary($0) }
            // Keep Notability's page order when the entries number their pages 1…n.
            let numbers = entries.compactMap { archive.int($0["kPageLayoutDocumentPageNumberKey"]) }
            if numbers.count == entries.count, Set(numbers) == Set(1...max(1, entries.count)) {
                entries = zip(numbers, entries).sorted { $0.0 < $1.0 }.map { $0.1 }
            }

            var top = 0.0
            for entry in entries.prefix(NotabilityReader.maxPages) {
                var slot = Slot(top: top, height: paperHeight, size: paperSize, pdfPage: nil)
                if let reference = pdfReference(entry), let document = pdf(named: reference.file) {
                    // 1-based; a note holding a 0 counts from 0.
                    let index = reference.page == 0 ? 0 : reference.page - 1
                    if index < document.pageCount, let page = document.page(at: index) {
                        let box = page.bounds(for: .cropBox)
                        let turned = page.rotation % 180 != 0
                        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
                        if size.width > 1, size.height > 1 {
                            slot.size = size
                            slot.height = (width * Double(size.height / size.width)).rounded(.up)
                            slot.pdfPage = page
                        }
                    }
                }
                slots.append(slot)
                top += slot.height
            }
        }

        mutating func pdf(named name: String) -> PDFDocument? {
            if let cached = pdfs[name] { return cached }
            guard let data = package.read("PDFs/" + name) ?? package.read(name),
                  let document = PDFDocument(data: data) else {
                note("a PDF that was missing from the note")
                return nil
            }
            if document.isLocked && !document.unlock(withPassword: "") {
                note("a password-protected PDF")
                return nil
            }
            pdfs[name] = document
            return document
        }

        func slot(_ index: Int) -> Slot {
            if index < slots.count { return slots[index] }
            let end = slots.last.map { $0.top + $0.height } ?? 0
            return Slot(top: end + Double(index - slots.count) * paperHeight, height: paperHeight, size: paperSize, pdfPage: nil)
        }

        /// The page a document y falls on (content above the first page goes on it).
        func pageIndex(forY y: Double) -> Int {
            guard y.isFinite, y > 0 else { return 0 }
            let end = slots.last.map { $0.top + $0.height } ?? 0
            if y < end {
                // Binary search: the last slot whose top is at or above y.
                var low = 0
                var high = slots.count - 1
                while low < high {
                    let middle = (low + high + 1) / 2
                    if slots[middle].top <= y { low = middle } else { high = middle - 1 }
                }
                return low
            }
            let extra = ((y - end) / paperHeight).rounded(.down)
            guard extra.isFinite else { return NotabilityReader.maxPages - 1 }
            return min(NotabilityReader.maxPages - 1, slots.count + Int(min(extra, 1e6)))
        }

        /// Document units → page points on page `index`.
        func toPage(_ point: CGPoint, page index: Int) -> CGPoint {
            let slot = self.slot(index)
            let scale = Double(slot.size.width) / width
            return CGPoint(x: (Double(point.x) + inset) * scale, y: (Double(point.y) - slot.top) * scale)
        }

        func scale(onPage index: Int) -> Double {
            Double(slot(index).size.width) / width
        }

        // MARK: Paper

        func paper(attributes: PlistValue?) -> (PaperStyle, CGFloat?) {
            let line = archive.string(archive.get(attributes, "lineStyle2"))
            let toPoints = 612 / width
            if let line = line {
                let parts = line.split(separator: ":").map(String.init)
                let kind = parts.first?.lowercased() ?? ""
                var pitch: Double?
                if parts.count == 2, let s = Double(parts[1]) {
                    pitch = s * 37.6 * width / 716.8
                } else if parts.count >= 4, let s = Double(parts[parts.count - 1]) {
                    pitch = s * width / 8.5
                }
                let spacing = pitch.map { CGFloat(max(6, min(120, $0 * toPoints))) }
                switch kind {
                case "lines": return (.lined, spacing)
                case "dots": return (.dotted, spacing)
                case "grid": return (.grid, spacing)
                default: return (.blank, nil)
                }
            }
            let old = archive.int(archive.get(attributes, "lineStyle")) ?? archive.int(archive.get(root, "paperLineStyle"))
            let pitch = CGFloat(18.8 * toPoints * width / 716.8)
            switch old {
            case 1?: return (.lined, pitch)
            case 9?: return (.dotted, pitch)
            default: return (.blank, nil)
            }
        }

        // MARK: Ink

        func isHighlighter(_ curve: Curve) -> Bool {
            curve.style == 4 || (curve.style == nil && curve.rgba.3 < 255)
        }

        mutating func collectCurves(_ archive: KeyedArchive, _ hash: PlistValue, depth: Int) -> [Curve] {
            var curves = decodeHash(archive, hash)
            curves += decodeShapes(archive, hash)
            guard depth < 8 else { return curves }

            for blob in archive.array(archive.get(hash, "groupsArrays")) {
                guard let raw = archive.data(blob), let value = PropertyListReader.parse(raw) else { continue }
                let plain = KeyedArchive(plain: value)
                let group = plain.get(value, "inkGroup")
                var members: [Curve] = []
                for object in plain.array(plain.get(group, "inkGroupObjects")) {
                    let type = plain.int(plain.get(object, "type"))
                    if type == 1, let bytes = plain.data(plain.get(object, "object")),
                       let nested = KeyedArchive(data: bytes), let nestedRoot = nested.root {
                        members += collectCurves(nested, nestedRoot, depth: depth + 1)
                    } else if type == 2, let shape = plain.get(object, "object") {
                        members += shapeCurves(plain, shape, kind: plain.string(plain.get(shape, "kind")))
                    }
                }
                let transform = plain.array(plain.get(group, "transform")).compactMap { plain.number($0) }
                // A damaged transform is left out rather than throwing the ink off the page.
                if transform.count >= 6, transform[0..<4].allSatisfy({ $0.isFinite && abs($0) <= 1_000 }),
                   transform[4..<6].allSatisfy({ $0.isFinite && abs($0) <= 1e8 }) {
                    let t = CGAffineTransform(a: transform[0], b: transform[1], c: transform[2], d: transform[3], tx: transform[4], ty: transform[5])
                    let widthScale = min(1_000, max(0.01, hypot(transform[0], transform[1])))
                    for index in members.indices {
                        members[index].points = members[index].points.map { $0.applying(t) }
                        members[index].width *= widthScale
                    }
                }
                curves += members.filter { $0.points.allSatisfy { abs($0.x) < 1e9 && abs($0.y) < 1e9 } }
            }
            return curves
        }

        func decodeHash(_ archive: KeyedArchive, _ hash: PlistValue) -> [Curve] {
            var count = archive.int(archive.get(hash, "numcurves")) ?? 0
            guard count > 0 else { return [] }
            let counts = NotabilityParse.int32s(archive.data(archive.get(hash, "curvesnumpoints")))
            let values = NotabilityParse.floats(archive.data(archive.get(hash, "curvespoints")))
            let widths = NotabilityParse.floats(archive.data(archive.get(hash, "curveswidth")))
            let fractional = NotabilityParse.floats(archive.data(archive.get(hash, "curvesfractionalwidths")))
            let colors = [UInt8](archive.data(archive.get(hash, "curvescolors")) ?? Data())
            let styles = [UInt8](archive.data(archive.get(hash, "curvesstyles")) ?? Data())
            count = min(count, counts.count)

            var curves: [Curve] = []
            curves.reserveCapacity(count)
            let totalPoints = values.count / 2
            var p = 0
            var f = 0
            for i in 0..<count {
                let n = counts[i]
                guard n > 0 else { continue }
                guard p + n <= totalPoints else { break }
                let bezier = (n - 1) % 3 == 0
                let anchors = bezier ? (n - 1) / 3 + 1 : n
                var points: [CGPoint] = []
                points.reserveCapacity(n)
                var finite = true
                for j in 0..<n {
                    let x = Double(values[2 * (p + j)]), y = Double(values[2 * (p + j) + 1])
                    if !x.isFinite || !y.isFinite || abs(x) > 1e7 || abs(y) > 1e9 { finite = false }
                    points.append(CGPoint(x: x, y: y))
                }
                var widthsHere = Array(fractional[min(f, fractional.count)..<min(f + anchors, fractional.count)])
                while widthsHere.count < anchors { widthsHere.append(widthsHere.last ?? 1) }
                let rgba: (UInt8, UInt8, UInt8, UInt8) = 4 * i + 4 <= colors.count
                    ? (colors[4 * i], colors[4 * i + 1], colors[4 * i + 2], colors[4 * i + 3])
                    : (0, 0, 0, 255)
                let width = i < widths.count && widths[i].isFinite && widths[i] > 0 ? Double(widths[i]) : 1.4
                if finite {
                    curves.append(Curve(points: points, width: width, fractional: widthsHere, rgba: rgba,
                                        style: i < styles.count ? Int(styles[i]) : nil, bezier: bezier))
                }
                p += n
                f += anchors
            }
            return curves
        }

        mutating func decodeShapes(_ archive: KeyedArchive, _ hash: PlistValue) -> [Curve] {
            guard let raw = archive.data(archive.get(hash, "shapes")), let value = PropertyListReader.parse(raw) else { return [] }
            let shapes: KeyedArchive
            let top: PlistValue?
            if let keyed = KeyedArchive(plist: value) {
                shapes = keyed
                top = keyed.root
            } else {
                shapes = KeyedArchive(plain: value)
                top = value
            }
            let list = shapes.array(shapes.get(top, "shapes"))
            let kinds = shapes.array(shapes.get(top, "kinds")).map { shapes.string($0) }
            var curves: [Curve] = []
            for (index, shape) in list.enumerated() {
                let kind = index < kinds.count ? kinds[index] : shapes.string(shapes.get(shape, "kind"))
                curves += shapeCurves(shapes, shape, kind: kind)
            }
            return curves
        }

        /// A shape-tool shape as straight-line strokes.
        mutating func shapeCurves(_ archive: KeyedArchive, _ shape: PlistValue, kind: String?) -> [Curve] {
            let appearance = archive.get(shape, "appearance")
            let width = archive.number(archive.get(appearance, "strokeWidth")) ?? 2
            var rgba: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 255)
            let components = archive.array(archive.get(archive.get(appearance, "strokeColor"), "rgba")).compactMap { archive.number($0) }
            if components.count >= 4 {
                func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
                rgba = (byte(components[0]), byte(components[1]), byte(components[2]), byte(components[3]))
            }
            let style = archive.int(archive.get(appearance, "style")) ?? 3
            let kind = (kind ?? "").lowercased()

            func corners() -> [CGPoint] {
                archive.array(archive.get(archive.get(shape, "rotatedRect"), "corners")).compactMap { NotabilityParse.point($0, archive) }
            }

            var paths: [[CGPoint]] = []
            switch kind {
            case "line":
                if let start = NotabilityParse.point(archive.get(shape, "startPt"), archive),
                   let end = NotabilityParse.point(archive.get(shape, "endPt"), archive) {
                    if let c1 = NotabilityParse.point(archive.get(shape, "controlPoint1"), archive),
                       let c2 = NotabilityParse.point(archive.get(shape, "controlPoint2"), archive) {
                        paths.append((0...24).map { cubic(start, c1, c2, end, CGFloat($0) / 24) })
                    } else {
                        paths.append([start, end])
                    }
                }
            case "circle", "ellipse":
                let c = corners()
                if c.count == 4 {
                    let center = CGPoint(x: c.map(\.x).reduce(0, +) / 4, y: c.map(\.y).reduce(0, +) / 4)
                    let a = CGPoint(x: (c[1].x - c[0].x) / 2, y: (c[1].y - c[0].y) / 2)
                    let b = CGPoint(x: (c[3].x - c[0].x) / 2, y: (c[3].y - c[0].y) / 2)
                    paths.append((0...72).map { step in
                        let t = CGFloat(step) / 72 * 2 * .pi
                        return CGPoint(x: center.x + a.x * cos(t) + b.x * sin(t), y: center.y + a.y * cos(t) + b.y * sin(t))
                    })
                }
            case "partialshape":
                if let raw = archive.data(archive.get(shape, "strokePath")) {
                    paths += cgPath(raw)
                }
            default:
                var points = archive.array(archive.get(shape, "points")).compactMap { NotabilityParse.point($0, archive) }
                if points.isEmpty { points = corners() }
                if points.isEmpty, case .array(let rect)? = archive.get(shape, "rect") {
                    let numbers = rect.flatMap { item -> [Double] in
                        archive.array(item).compactMap { archive.number($0) }
                    }
                    if numbers.count == 4 {
                        let r = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
                        points = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
                    }
                }
                let closedByDefault = kind != "polyline" && kind != "line"
                let closed = archive.has(shape, "isClosed") ? archive.bool(archive.get(shape, "isClosed")) : closedByDefault
                if points.count >= 2 {
                    if closed, let first = points.first { points.append(first) }
                    paths.append(points)
                }
            }

            if paths.isEmpty {
                note("some shapes")
                return []
            }
            shapeCount += 1
            return paths.filter { $0.count >= 2 }.map { path in
                Curve(points: path, width: width, fractional: Array(repeating: 1, count: path.count), rgba: rgba,
                      style: style == 4 ? 4 : 3, bezier: false)
            }
        }

        /// A Core Graphics path archived by Notability: a 4-byte tag, the element count, one type
        /// byte per element (0 move, 1 line, 2 quad, 3 cubic, 4 close), then Float64 points.
        func cgPath(_ raw: Data) -> [[CGPoint]] {
            let bytes = [UInt8](raw)
            guard bytes.count >= 8 else { return [] }
            let count = Int(UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24)
            guard count > 0, count < 100_000, 8 + count <= bytes.count else { return [] }
            var cursor = 8 + count
            func next() -> CGPoint? {
                guard cursor + 16 <= bytes.count else { return nil }
                func double(_ at: Int) -> Double {
                    var bits: UInt64 = 0
                    for i in 0..<8 { bits |= UInt64(bytes[at + i]) << (8 * UInt64(i)) }
                    return Double(bitPattern: bits)
                }
                let point = CGPoint(x: double(cursor), y: double(cursor + 8))
                cursor += 16
                return abs(point.x) < 1e9 && abs(point.y) < 1e9 ? point : nil
            }
            var paths: [[CGPoint]] = []
            var current: [CGPoint] = []
            for i in 0..<count {
                switch bytes[8 + i] {
                case 0:
                    if current.count >= 2 { paths.append(current) }
                    current = next().map { [$0] } ?? []
                case 1:
                    if let p = next() { current.append(p) }
                case 2:
                    if let c = next(), let p = next(), let start = current.last {
                        for step in 1...8 {
                            let t = CGFloat(step) / 8
                            let u = 1 - t
                            current.append(CGPoint(x: u * u * start.x + 2 * u * t * c.x + t * t * p.x,
                                                   y: u * u * start.y + 2 * u * t * c.y + t * t * p.y))
                        }
                    }
                case 3:
                    if let c1 = next(), let c2 = next(), let p = next(), let start = current.last {
                        for step in 1...12 { current.append(cubic(start, c1, c2, p, CGFloat(step) / 12)) }
                    }
                case 4:
                    if let first = current.first { current.append(first) }
                default:
                    return paths
                }
            }
            if current.count >= 2 { paths.append(current) }
            return paths
        }

        func cubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p3.x, y: a * p0.y + b * c1.y + c * c2.y + d * p3.y)
        }

        /// One curve as Inkwell strokes: the Bézier sampled densely, cut where it crosses pages.
        func strokes(from curve: Curve) -> [(page: Int, stroke: InkStroke)] {
            guard let first = curve.points.first else { return [] }

            // Sample points in document units, each with its width multiplier.
            var samples: [(point: CGPoint, factor: Float)] = []
            if curve.bezier && curve.points.count >= 4 {
                let segments = (curve.points.count - 1) / 3
                samples.append((first, curve.fractional.first ?? 1))
                for s in 0..<segments {
                    let p0 = curve.points[3 * s], c1 = curve.points[3 * s + 1], c2 = curve.points[3 * s + 2], p3 = curve.points[3 * s + 3]
                    let f0 = s < curve.fractional.count ? curve.fractional[s] : 1
                    let f1 = s + 1 < curve.fractional.count ? curve.fractional[s + 1] : f0
                    let length = hypot(c1.x - p0.x, c1.y - p0.y) + hypot(c2.x - c1.x, c2.y - c1.y) + hypot(p3.x - c2.x, p3.y - c2.y)
                    let wanted = (length / 1.5).rounded(.up)
                    let steps = wanted.isFinite ? max(1, Int(min(16, wanted))) : 1
                    for step in 1...steps {
                        let t = CGFloat(step) / CGFloat(steps)
                        samples.append((cubic(p0, c1, c2, p3, t), f0 + (f1 - f0) * Float(t)))
                    }
                }
            } else {
                for (index, point) in curve.points.enumerated() {
                    samples.append((point, index < curve.fractional.count ? curve.fractional[index] : 1))
                }
            }

            let curveWidth = curve.width.isFinite && curve.width > 0 ? min(curve.width, 2_000) : 1.4
            let highlighter = isHighlighter(curve)
            let kind: InkKind = highlighter ? .highlighter : (curve.style == 5 ? .pencil : .pen)
            let color = UInt32(curve.rgba.0) << 16 | UInt32(curve.rgba.1) << 8 | UInt32(curve.rgba.2)
            let factors = samples.map { max(0.05, $0.factor.isFinite ? $0.factor : 1) }
            let largest = factors.max() ?? 1
            let mean = factors.reduce(0, +) / Float(max(1, factors.count))

            // Split into runs that stay on one page (a run keeps the point before it, so the
            // line stays joined across the page break).
            var runs: [(page: Int, indices: [Int])] = []
            for index in samples.indices {
                let page = pageIndex(forY: Double(samples[index].point.y))
                if let last = runs.last, last.page == page {
                    runs[runs.count - 1].indices.append(index)
                } else {
                    runs.append((page, index > 0 ? [index - 1, index] : [index]))
                }
            }

            var result: [(page: Int, stroke: InkStroke)] = []
            for run in runs {
                let scale = Float(self.scale(onPage: run.page))
                let base = Float(curveWidth) * scale
                var width: Float
                var pressures: [Float]
                switch kind {
                case .highlighter:
                    width = base * mean
                    pressures = run.indices.map { _ in 0.5 }
                case .pencil:
                    width = base * max(1, largest / 1.55)
                    pressures = run.indices.map { min(1, max(0, (base * factors[$0] / width - 0.45) / 1.1)) }
                case .pen:
                    width = base * max(1, largest / 1.45)
                    pressures = run.indices.map { min(1, max(0, (base * factors[$0] / width - 0.55) / 0.9)) }
                }
                width = max(0.3, width)
                let points = zip(run.indices, pressures).map { index, pressure in
                    InkPoint(toPage(samples[index].point, page: run.page), pressure: pressure)
                }
                result.append((run.page, InkStroke(id: UUID(), kind: kind, style: .ballpoint, color: color, width: width, points: points)))
            }
            return result
        }

        // MARK: Pictures

        mutating func picture(_ object: PlistValue) -> (page: Int, picture: NotabilityNote.Picture)? {
            let figure = archive.get(object, "figure")
            let snapshot = archive.get(archive.get(figure, "FigureBackgroundObjectKey"), "kImageObjectSnapshotKey")
            guard let path = archive.string(archive.get(snapshot, "relativePath"))
                    ?? archive.string(archive.get(archive.get(object, "contentSnapshot"), "relativePath")),
                  let data = package.read(path) ?? package.read("Images/" + path),
                  var image = UIImage(data: data) else {
                note("some pictures")
                return nil
            }
            guard let origin = NotabilityParse.point(archive.get(object, "documentOrigin"), archive)
                    ?? NotabilityParse.point(archive.get(object, "documentContentOrigin"), archive),
                  let sizeValue = NotabilityParse.point(archive.get(object, "unscaledContentSize"), archive),
                  sizeValue.x >= 1, sizeValue.y >= 1 else {
                note("some pictures")
                return nil
            }

            let pixels = image.size.width * image.scale * image.size.height * image.scale
            guard pixels.isFinite, pixels <= 80_000_000 else {
                note("some pictures")
                return nil
            }
            var changed = false
            if image.imageOrientation != .up {
                image = upright(image)
                changed = true
            }
            // Cropped in Notability: the crop rect is in the picture's pixels.
            if archive.get(figure, "$0") != nil,
               let crop = NotabilityParse.rect(archive.string(archive.get(figure, "FigureCropRectKey"))),
               let cgImage = image.cgImage {
                let full = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
                let area = crop.integral.intersection(full)
                if !area.isNull, area.width >= 1, area.height >= 1, area != full, let cropped = cgImage.cropping(to: area) {
                    image = UIImage(cgImage: cropped)
                    changed = true
                }
            }

            let page = pageIndex(forY: Double(origin.y))
            let topLeft = toPage(origin, page: page)
            var scale = CGFloat(self.scale(onPage: page))
            if let contentScale = archive.number(archive.get(object, "contentScale")), contentScale > 0, contentScale <= 20 {
                scale *= CGFloat(contentScale)
            }
            var frame = CGRect(origin: topLeft, size: CGSize(width: sizeValue.x * scale, height: sizeValue.y * scale))
            frame.size = limited(frame.size, onPage: page)

            var rotation = CGFloat(archive.number(archive.get(object, "rotationDegrees")) ?? 0)
            if !rotation.isFinite { rotation = 0 }
            rotation = rotation.truncatingRemainder(dividingBy: 2 * .pi)
            let flipX = archive.bool(archive.get(object, "isFlippedHorizontal"))
            let flipY = archive.bool(archive.get(object, "isFlippedVertical"))
            var output: Data?
            if abs(rotation) > 0.002 || flipX || flipY {
                let turned = transformed(image, frame: frame, rotation: rotation, flipX: flipX, flipY: flipY)
                frame = turned.frame
                output = turned.data
            } else if changed {
                output = encode(image)
            } else {
                output = data
            }
            guard let bytes = output else { return nil }
            return (page, NotabilityNote.Picture(frame: frame, data: bytes))
        }

        /// At most four pages across, keeping the shape.
        func limited(_ size: CGSize, onPage index: Int) -> CGSize {
            let page = slot(index).size
            let limit = max(page.width, page.height) * 4
            let longest = max(size.width, size.height)
            guard longest > limit else { return size }
            return CGSize(width: size.width * limit / longest, height: size.height * limit / longest)
        }

        func upright(_ image: UIImage) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }

        func encode(_ image: UIImage) -> Data? {
            if let cgImage = image.cgImage {
                switch cgImage.alphaInfo {
                case .none, .noneSkipFirst, .noneSkipLast:
                    return image.jpegData(compressionQuality: 0.9)
                default:
                    return image.pngData()
                }
            }
            return image.pngData()
        }

        /// Rotated or flipped pictures are drawn turned, on a transparent picture the size of
        /// the turned frame.
        func transformed(_ image: UIImage, frame: CGRect, rotation: CGFloat, flipX: Bool, flipY: Bool) -> (frame: CGRect, data: Data?) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let bounds = CGRect(x: -frame.width / 2, y: -frame.height / 2, width: frame.width, height: frame.height)
                .applying(CGAffineTransform(rotationAngle: rotation))
            let outer = CGRect(x: center.x + bounds.minX, y: center.y + bounds.minY, width: bounds.width, height: bounds.height)
            let pixelsPerPoint = min(4, max(1, image.size.width / max(frame.width, 1)))
            let longest = max(outer.width, outer.height) * pixelsPerPoint
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(pixelsPerPoint, 3000 / max(longest / pixelsPerPoint, 1))
            format.opaque = false
            let rendered = UIGraphicsImageRenderer(size: outer.size, format: format).image { context in
                let cg = context.cgContext
                cg.translateBy(x: outer.width / 2, y: outer.height / 2)
                cg.rotate(by: rotation)
                cg.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
                image.draw(in: CGRect(x: -frame.width / 2, y: -frame.height / 2, width: frame.width, height: frame.height))
            }
            return (outer, rendered.pngData())
        }

        // MARK: Text

        func runs(_ attributed: PlistValue?) -> (text: String, size: Double?, color: UInt32?) {
            let entries = archive.dictionary(attributed)
            let text = archive.string(entries["stringKey"]) ?? ""
            var size: Double?
            var color: UInt32?
            for range in archive.array(entries["subRangesKey"]) {
                let fields = archive.dictionary(range)
                if size == nil {
                    size = archive.number(archive.dictionary(fields["subRangeFontKey"])["NSFontSizeAttribute"])
                }
                if color == nil {
                    color = NotabilityParse.rgb(crossPlatform: archive.string(fields["subRangeColorCrossPlatformKey"]))
                }
                if size != nil && color != nil { break }
            }
            return (text, size, color)
        }

        func textBox(_ object: PlistValue) -> (page: Int, box: NotabilityNote.TextBox)? {
            let content = runs(archive.get(archive.get(object, "textStore"), "attributedString"))
            let text = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  let origin = NotabilityParse.point(archive.get(object, "documentOrigin"), archive)
                    ?? NotabilityParse.point(archive.get(object, "documentContentOrigin"), archive),
                  let size = NotabilityParse.point(archive.get(object, "unscaledContentSize"), archive) else { return nil }
            let page = pageIndex(forY: Double(origin.y))
            let scale = CGFloat(self.scale(onPage: page))
            let frame = CGRect(origin: toPage(origin, page: page),
                               size: limited(CGSize(width: max(40, size.x * scale), height: max(24, size.y * scale)), onPage: page))
            let fontSize = CGFloat(content.size ?? 16) * scale
            return (page, NotabilityNote.TextBox(frame: frame, text: content.text.trimmingCharacters(in: .newlines),
                                                 fontSize: max(6, min(144, fontSize)),
                                                 colorHex: InkColor.hex(content.color ?? 0)))
        }

        /// Text typed straight onto the page has no position; it starts at the top of page 1.
        /// False when it was too long to bring over all of it.
        func addFlowText(to pages: inout [NotabilityNote.Page]) -> Bool {
            let content = runs(archive.get(rich, "attributedString"))
            var lines = content.text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            guard lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return true }

            let fontSize = CGFloat(max(6, min(144, (content.size ?? 16) * scale(onPage: 0))))
            let colorHex = InkColor.hex(content.color ?? 0)
            let lineHeight = fontSize * 1.3
            var pageIndex = 0
            var chunk: [String] = []
            var used: CGFloat = 0

            func flush() {
                guard !chunk.isEmpty, pageIndex < pages.count else { return }
                let page = pages[pageIndex]
                let frame = CGRect(x: 36, y: 36, width: page.size.width - 72, height: max(lineHeight, used + lineHeight / 2))
                pages[pageIndex].texts.insert(NotabilityNote.TextBox(frame: frame, text: chunk.joined(separator: "\n"),
                                                                     fontSize: fontSize, colorHex: colorHex), at: 0)
                chunk = []
                used = 0
            }

            for line in lines {
                let width = max(100, pages[min(pageIndex, pages.count - 1)].size.width - 72)
                let perLine = max(1, Int(min(100_000, width / (fontSize * 0.5))))
                let height = CGFloat(max(1, (line.count + perLine - 1) / perLine)) * lineHeight
                let available = pages[min(pageIndex, pages.count - 1)].size.height - 72
                if used + height > available, !chunk.isEmpty {
                    flush()
                    guard pageIndex + 1 < NotabilityReader.maxPages else { return false }
                    pageIndex += 1
                    if pageIndex >= pages.count {
                        let size = pages[pages.count - 1].pdfPage == nil ? pages[pages.count - 1].size : paperSize
                        pages.append(NotabilityNote.Page(size: size, pdfPage: nil))
                    }
                }
                chunk.append(line)
                used += height
            }
            flush()
            return true
        }
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
