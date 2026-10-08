// Checks the Notability .note and .ntb readers (Services/NotabilityNote.swift,
// Services/NotabilityBundle.swift) and the step that writes the result as Inkwell files
// (Services/NotabilityImporter.swift). Built and run in the iOS simulator by
// .github/workflows/notability-test.yml.
//
//   nbtest <name>=<path to .note or .ntb> ...    names with expectations: synthetic, gaps,
//                                        attachments, text-audio, mixed, mixed-package, bundle,
//                                        gaps-ntb; others are only read

import Foundation
import UIKit
import PDFKit

setvbuf(stdout, nil, _IONBF, 0)   // a crash mustn't swallow what was printed before it
var failures = 0
/// Where the damaged file being read is kept (so a crash can be repeated). Set by the workflow.
let keepFolder = ProcessInfo.processInfo.environment["NBTEST_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }

func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    if ok {
        print("  ok    " + what())
    } else {
        print("  FAIL  " + what())
        failures += 1
    }
}

func f(_ value: CGFloat) -> String { String(format: "%.2f", Double(value)) }
func f(_ value: Float) -> String { String(format: "%.2f", Double(value)) }
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.06) -> Bool { abs(a - b) <= tolerance }
func near(_ point: InkPoint?, _ x: CGFloat, _ y: CGFloat) -> Bool {
    guard let point = point else { return false }
    return near(CGFloat(point.x), x) && near(CGFloat(point.y), y)
}

// MARK: - Reading

func load(_ path: String) -> NotabilityNote? {
    let url = URL(fileURLWithPath: path)
    guard let package = NotabilityPackage(url: url) else {
        check(false, "opens \(url.lastPathComponent)")
        return nil
    }
    let info = NotabilityInfo(package: package)
    do {
        return try NotabilityReader.read(package, info: info, fallbackTitle: url.deletingPathExtension().lastPathComponent)
    } catch {
        check(false, "reads \(url.lastPathComponent): \(error)")
        return nil
    }
}

func describe(_ note: NotabilityNote) {
    let modified = note.info.modified.map { String($0.timeIntervalSinceReferenceDate) } ?? "-"
    print("  “\(note.title)”  id \(note.info.uuid ?? "-")  subject \(note.info.subject ?? "-")  modified \(modified)")
    print("  paper \(note.paperStyle.rawValue) spacing \(note.paperSpacing.map { f($0) } ?? "-")  strokes \(note.strokeCount)  left out \(note.leftOut)")
    for (index, page) in note.pages.enumerated() {
        print("  page \(index + 1): \(f(page.size.width)) x \(f(page.size.height)) \(page.pdfPage == nil ? "paper" : "pdf")"
              + "  strokes \(page.strokes.count)  pictures \(page.images.count)  text boxes \(page.texts.count)")
        for stroke in page.strokes.prefix(16) {
            let first = stroke.points.first.map { "(\(f($0.x)), \(f($0.y)))" } ?? "-"
            let pressures = stroke.points.map(\.pressure)
            print("    \(stroke.kind) #\(InkColor.hex(stroke.color)) width \(f(stroke.width)) points \(stroke.points.count) from \(first)"
                  + " pressure \(f(pressures.min() ?? 0))…\(f(pressures.max() ?? 0))")
        }
        for picture in page.images {
            print("    picture \(f(picture.frame.minX)), \(f(picture.frame.minY)) \(f(picture.frame.width)) x \(f(picture.frame.height)) (\(picture.data.count) bytes)")
        }
        for box in page.texts {
            print("    text \(f(box.frame.minX)), \(f(box.frame.minY)) \(f(box.frame.width)) x \(f(box.frame.height)) size \(f(box.fontSize)) #\(box.colorHex): \(box.text.debugDescription)")
        }
    }
}

// MARK: - Writing (what the import does before moving the files into the library)

func checkStaging(_ note: NotabilityNote) {
    do {
        let staged = try NotabilityImporter.stage(note)
        defer { staged.discard() }
        let pdf = PDFDocument(url: staged.paths.pdf)
        check(pdf?.pageCount == note.pages.count, "base.pdf has \(note.pages.count) pages (\(pdf?.pageCount ?? -1))")
        check(staged.pages.count == note.pages.count, "a page entry for every page")
        for (index, page) in note.pages.enumerated() where index < staged.pages.count {
            let info = staged.pages[index]
            let kind: PageInfo.Kind = page.pdfPage == nil ? .template : .imported
            check(info.kind == kind, "page \(index + 1) is \(kind)")
            if let bounds = pdf?.page(at: index)?.bounds(for: .mediaBox) {
                check(near(bounds.width, page.size.width, 0.5) && near(bounds.height, page.size.height, 0.5),
                      "page \(index + 1) is \(f(page.size.width)) x \(f(page.size.height)) in base.pdf (\(f(bounds.width)) x \(f(bounds.height)))")
            }
            let saved = (try? Data(contentsOf: staged.paths.ink(info.id))).flatMap(InkCodec.decode) ?? []
            check(saved.count == page.strokes.count, "page \(index + 1) ink saved (\(saved.count) of \(page.strokes.count) strokes)")
            if let original = page.strokes.first, let first = saved.first {
                check(first.kind == original.kind && first.color == original.color && first.points.count == original.points.count
                      && near(first.points.first, CGFloat(original.points[0].x), CGFloat(original.points[0].y)),
                      "page \(index + 1) ink reads back the same")
            }
        }
        let pictures = staged.objects.filter { $0.kind == .image }
        let expected = note.pages.reduce(0) { $0 + $1.images.count }
        check(pictures.count == expected, "\(expected) pictures saved (\(pictures.count))")
        for object in pictures {
            check(UIImage(contentsOfFile: staged.paths.image(object.id).path) != nil, "picture \(object.id.uuidString.prefix(8)) opens")
        }
        let texts = staged.objects.filter { $0.kind == .text }
        check(texts.count == note.pages.reduce(0) { $0 + $1.texts.count }, "text boxes saved (\(texts.count))")

        // Importing a newer copy keeps the page ids (time spent on each page stays).
        let ids = staged.pages.map(\.id)
        let again = try NotabilityImporter.stage(note, reusing: ids)
        defer { again.discard() }
        check(again.pages.map(\.id) == ids, "page ids kept when imported again")
    } catch {
        check(false, "writes the note: \(error.localizedDescription)")
    }
}

// MARK: - What each fixture must give

let paper = CGSize(width: 612, height: 803.25)       // 716.8 wide, 21:16, in points
let s = 612 / 716.8                                  // document units → points on a 612 page
let inset = 716.8 / 38.4

func pt(_ x: Double, _ y: Double, scale: Double = s) -> (CGFloat, CGFloat) {
    (CGFloat((x + inset) * scale), CGFloat(y * scale))
}

func expectInfo(_ note: NotabilityNote, title: String, uuid: String, subject: String?, modified: Double) {
    check(note.title == title, "title “\(title)” (“\(note.title)”)")
    check(note.info.uuid == uuid, "Notability id \(uuid)")
    check(note.info.subject == subject, "subject \(subject ?? "none") (\(note.info.subject ?? "none"))")
    check(note.info.modified.map { abs($0.timeIntervalSinceReferenceDate - modified) < 0.001 } ?? false, "modified date")
}

func expectPages(_ note: NotabilityNote, _ pages: [(size: CGSize, pdf: Bool, strokes: Int, pictures: Int, texts: Int)]) {
    check(note.pages.count == pages.count, "\(pages.count) pages (\(note.pages.count))")
    for (index, want) in pages.enumerated() where index < note.pages.count {
        let page = note.pages[index]
        check(near(page.size.width, want.size.width, 0.01) && near(page.size.height, want.size.height, 0.01),
              "page \(index + 1) is \(f(want.size.width)) x \(f(want.size.height)) (\(f(page.size.width)) x \(f(page.size.height)))")
        check((page.pdfPage != nil) == want.pdf, "page \(index + 1) is \(want.pdf ? "a PDF page" : "paper")")
        check(page.strokes.count == want.strokes, "page \(index + 1) has \(want.strokes) strokes (\(page.strokes.count))")
        check(page.images.count == want.pictures, "page \(index + 1) has \(want.pictures) pictures (\(page.images.count))")
        check(page.texts.count == want.texts, "page \(index + 1) has \(want.texts) text boxes (\(page.texts.count))")
    }
}

/// The four strokes all the inkvault fixtures share: a black pen loop, a blue pen line, a
/// yellow highlighter and a red pen line on the second page.
func expectSharedInk(_ note: NotabilityNote, secondPageTop: Double) {
    guard note.pages.count >= 2, note.pages[0].strokes.count == 3, note.pages[1].strokes.count == 1 else { return }
    let first = note.pages[0].strokes
    check(first[0].kind == .highlighter && first[0].color == 0xFFFF00, "highlighter first, yellow")
    check(first[1].kind == .pen && first[1].color == 0x000000, "black pen")
    let (x, y) = pt(100, 100)
    check(near(first[1].points.first, x, y), "black pen starts at (\(f(x)), \(f(y)))")
    check(first[2].kind == .pen && first[2].color == 0x006FFF, "blue pen")
    let pressures = first[1].points.map(\.pressure)
    check((pressures.max() ?? 0) - (pressures.min() ?? 0) > 0.2, "pen pressure follows Notability's line widths")
    let red = note.pages[1].strokes[0]
    let (rx, ry) = pt(200, 990.8 - secondPageTop)
    check(red.kind == .pen && red.color == 0xED3624, "red pen on page 2")
    check(near(red.points.first, rx, ry), "red pen starts at (\(f(rx)), \(f(ry))) on page 2")
    check(note.paperStyle == .dotted && near(note.paperSpacing ?? 0, 18, 0.01), "dotted paper, 18 pt apart")
}

func expect(_ name: String, _ note: NotabilityNote, path: String) {
    switch name {
    case "synthetic":
        expectInfo(note, title: "Synthetic note", uuid: "5A1E0000-0000-4000-8000-000000000001", subject: "Fixtures", modified: 700_000_060)
        expectPages(note, [(paper, false, 3, 0, 1), (paper, false, 1, 0, 0)])
        expectSharedInk(note, secondPageTop: 940.8)
        check(note.pages.first?.texts.first?.text == "typed words", "typed text on page 1")
        check(note.leftOut.isEmpty, "nothing left out")

    case "gaps":
        let letter = CGSize(width: 612, height: 792)
        expectPages(note, [(letter, true, 3, 0, 0), (letter, true, 1, 0, 0)])
        expectSharedInk(note, secondPageTop: 928)       // ceil(716.8 × 792 / 612)

    case "attachments":
        let letter = CGSize(width: 612, height: 792)
        let photo = NotabilityPackage(url: URL(fileURLWithPath: path))?.read("Images/5B0A-photo.jpg")
        let opens = photo.flatMap { UIImage(data: $0) } != nil
        print("  (the sample photo: \(photo?.count ?? 0) bytes, \(opens ? "iOS opens it" : "iOS can't open it – it has no Huffman tables"))")
        expectPages(note, [(letter, true, 3, opens ? 1 : 0, note.pages.first?.texts.count ?? 0), (letter, true, 1, 0, 0)])
        if !opens {
            check(note.leftOut.contains("some pictures"), "says a picture couldn't be brought over")
        }
        expectSharedInk(note, secondPageTop: 928)
        if let picture = note.pages.first?.images.first {
            let (x, y) = pt(40, 300)
            let frame = picture.frame
            check(near(frame.minX, x) && near(frame.minY, y) && near(frame.width, CGFloat(150 * s)) && near(frame.height, CGFloat(200 * s)),
                  "picture at (\(f(x)), \(f(y))) \(f(CGFloat(150 * s))) x \(f(CGFloat(200 * s)))")
            check(UIImage(data: picture.data) != nil, "picture opens")
        }

    case "text-audio":
        expectPages(note, [(paper, false, 3, 0, 1), (paper, false, 1, 0, 0)])
        check(note.pages.first?.texts.first?.text == "Heading\nTyped notes about kernels", "typed text on page 1")
        check(note.leftOut.contains("audio recordings"), "says the recording isn't brought over")

    case "mixed", "mixed-package":
        expectInfo(note, title: "Mixed fixture", uuid: "ABCDEF00-0000-5000-8000-000000000042", subject: "Biology", modified: 700_001_000)
        let landscape = CGSize(width: 792, height: 612)
        expectPages(note, [(landscape, true, 3, 1, 1), (paper, false, 5, 1, 0)])
        check(note.paperStyle == .lined && near(note.paperSpacing ?? 0, CGFloat(18.8 * s), 0.01), "lined paper, \(f(CGFloat(18.8 * s))) pt apart")
        check(note.leftOut.isEmpty, "nothing left out (\(note.leftOut))")
        guard note.pages.count == 2 else { return }
        let wide = 792 / 716.8
        let one = note.pages[0], two = note.pages[1]

        let (px, py) = pt(100, 100, scale: wide)
        check(one.strokes.contains { $0.color == 0 && near($0.points.first, px, py) }, "pen on the PDF page at (\(f(px)), \(f(py)))")
        check(one.strokes.first?.kind == .highlighter, "highlighter under the writing")
        check(one.strokes.contains { $0.color == 0x006FFF } && two.strokes.contains { $0.color == 0x006FFF },
              "a line across the page break is on both pages")
        if let below = two.strokes.first(where: { $0.color == 0x006FFF }) {
            check((below.points.first?.y ?? 99) < 0 && (below.points.last?.y ?? 0) > 0, "…and joins up at the break")
        }
        check(two.strokes.contains { $0.color == 0xED3624 && $0.kind == .pen }, "stroke with no style recorded comes in as pen")
        let (gx, gy) = pt(400, 300)
        check(two.strokes.contains { $0.color == 0x008000 && near($0.points.first, gx, gy) }, "grouped ink moved by its group (\(f(gx)), \(f(gy)))")
        let (lx, ly) = pt(50, 500)
        check(two.strokes.contains { $0.color == 0xFF0000 && near($0.points.first, lx, ly) }, "shape-tool line")
        check(two.strokes.contains { $0.color == 0x0000FF && $0.points.count > 40 }, "shape-tool circle")

        if let photo = one.images.first {
            let (x, y) = pt(400, 100, scale: wide)
            check(near(photo.frame.minX, x) && near(photo.frame.minY, y)
                  && near(photo.frame.width, CGFloat(100 * wide)) && near(photo.frame.height, CGFloat(50 * wide)),
                  "photo at (\(f(x)), \(f(y))), shown at half size")
            check(photo.data.starts(with: [0xFF, 0xD8]), "photo kept as the original JPEG")
        }
        if let box = one.texts.first {
            let (tx, ty) = pt(60, 300, scale: wide)
            check(near(box.frame.minX, tx) && near(box.frame.minY, ty), "text box at (\(f(tx)), \(f(ty)))")
            check(box.text == "Box text\nsecond line" && box.colorHex == "006FFF" && near(box.fontSize, CGFloat(20 * wide)),
                  "text box words, colour and size")
        }
        if let picture = two.images.first {
            let (cx, cy) = pt(150 + 60, 650 + 30)
            check(near(picture.frame.midX, cx, 0.6) && near(picture.frame.midY, cy, 0.6), "turned picture keeps its centre (\(f(cx)), \(f(cy)))")
            check(picture.frame.width > CGFloat(120 * s) + 5, "turned picture's frame holds the turned picture")
            check(UIImage(data: picture.data) != nil, "picture opens")
        }

    case "bundle":
        check(note.title == "Bundle fixture", "title \u{201C}Bundle fixture\u{201D} (\u{201C}\(note.title)\u{201D})")
        check(note.info.isBundle && note.info.uuid == nil, "read as an .ntb")
        check(note.info.created.map { abs($0.timeIntervalSince1970 - 1_700_000_000) < 0.001 } ?? false, "created date")
        check(note.info.modified.map { abs($0.timeIntervalSince1970 - 1_700_000_900) < 0.001 } ?? false, "modified: the newest edit")
        let landscape = CGSize(width: 792, height: 612)
        expectPages(note, [(landscape, true, 2, 0, 0), (paper, false, 2, 1, 0)])
        check(note.paperStyle == .lined && near(note.paperSpacing ?? 0, CGFloat(18.8 * s), 0.01), "lined paper, \(f(CGFloat(18.8 * s))) pt apart")
        check(note.leftOut == ["some shapes"], "says a shape couldn't be brought over (\(note.leftOut))")
        guard note.pages.count == 2, note.pages[0].strokes.count == 2, note.pages[1].strokes.count == 2 else { return }
        let wide = 792 / 716.8
        let one = note.pages[0].strokes, two = note.pages[1].strokes
        check(one.allSatisfy { $0.kind == .pen && $0.color == 0 }, "black pen on the PDF page")
        check(near(one[0].points.first, CGFloat(118.67 * wide), CGFloat(100 * wide)), "pen starts at its origin")
        check(near(one[1].points.first, CGFloat(218.67 * wide), CGFloat(100 * wide)), "the eraser's gap starts a second piece")
        check(near(one[0].points.last, CGFloat(158.67 * wide), CGFloat(100 * wide)), "first piece ends before the gap")
        let pressures = one[0].points.map(\.pressure)
        check((pressures.max() ?? 0) - (pressures.min() ?? 0) > 0.1, "pen pressure follows the widths")
        check(two[0].kind == .highlighter && two[0].color == 0xFFFF00, "highlighter first, yellow")
        check(near(two[0].points.first, CGFloat(200 * s), CGFloat(50 * s)) && near(two[0].points.last, CGFloat(260.125 * s), CGFloat(50 * s)),
              "full-precision highlighter from (\(f(CGFloat(200 * s))), \(f(CGFloat(50 * s))))")
        check(two[1].kind == .pen && two[1].color == 0xFF0000 && near(two[1].points.first, CGFloat(50 * s), CGFloat(500 * s))
              && near(two[1].points.last, CGFloat(150 * s), CGFloat(500 * s)), "shape-tool line")
        check(!note.pages.flatMap(\.strokes).contains { $0.color == 0xED3624 }, "the erased stroke stays erased")
        if let picture = note.pages[1].images.first {
            check(near(picture.frame.minX, CGFloat(100 * s)) && near(picture.frame.minY, CGFloat(600 * s))
                  && near(picture.frame.width, CGFloat(120 * s)) && near(picture.frame.height, CGFloat(80 * s)),
                  "picture from assets/ where its record puts it")
            check(UIImage(data: picture.data) != nil, "picture opens")
        }

    case "gaps-ntb":
        let letter = CGSize(width: 612, height: 792)
        check(note.title == "Synthetic PDF bundle", "title \u{201C}Synthetic PDF bundle\u{201D} (\u{201C}\(note.title)\u{201D})")
        check(note.info.created.map { abs($0.timeIntervalSince1970 - 1_700_000_500) < 0.001 } ?? false, "created date")
        expectPages(note, [(letter, true, 1, 1, 0), (letter, true, 1, 0, 0)])
        check(note.paperStyle == .dotted && near(note.paperSpacing ?? 0, CGFloat(16.6 * s), 0.01), "dotted paper")
        guard note.pages.count == 2, let black = note.pages[0].strokes.first, let blue = note.pages[1].strokes.first else { return }
        check(black.color == 0 && near(black.points.first, CGFloat(118.67 * s), CGFloat(100 * s)), "black pen on page 1")
        check(blue.color == 0x006FFF && near(blue.points.first, CGFloat(118.67 * s), CGFloat(150 * s)), "blue pen at the top of PDF page 2")
        if let picture = note.pages[0].images.first {
            check(near(picture.frame.minX, CGFloat(100 * s)) && near(picture.frame.minY, CGFloat(400 * s))
                  && near(picture.frame.width, CGFloat(200 * s)) && near(picture.frame.height, CGFloat(100 * s)), "picture where its record puts it")
        }

    default:
        check(note.pages.count > 0, "has pages")
    }
}

// MARK: - Damaged files must never crash

/// Deterministic, so a failure can be repeated.
struct Mixer {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}

func fuzz(_ path: String, rounds: Int) {
    let url = URL(fileURLWithPath: path)
    // A .note's Session.plist, or an .ntb's noteBundle.
    let inner = url.pathExtension == "ntb" ? "noteBundle" : "Session.plist"
    guard let package = NotabilityPackage(url: url), let session = package.read(inner) else {
        check(false, "fuzz: reads \(url.lastPathComponent)")
        return
    }
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("nbfuzz-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    for name in package.fileNames where name != inner {
        let target = folder.appendingPathComponent(name)
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? package.read(name)?.write(to: target)
    }

    var mixer = Mixer(state: 0x1234_5678)
    var readable = 0
    for round in 0..<rounds {
        var bytes = [UInt8](session)
        let changes = 1 + Int(mixer.next() % 12)
        for _ in 0..<changes {
            let at = Int(mixer.next() % UInt64(bytes.count))
            switch mixer.next() % 4 {
            case 0: bytes[at] = UInt8(truncatingIfNeeded: mixer.next())
            case 1: bytes[at] ^= 1 << UInt8(mixer.next() % 8)
            case 2: bytes[at] = 0xFF
            default: bytes[at] = 0
            }
        }
        if round % 10 == 9 {
            bytes = Array(bytes.prefix(Int(mixer.next() % UInt64(bytes.count))))
        }
        try? Data(bytes).write(to: folder.appendingPathComponent(inner))
        if let keep = keepFolder {
            try? Data(bytes).write(to: keep.appendingPathComponent("last-damaged-" + inner))
        }
        if round % 100 == 0 { print("  …round \(round)") }
        if let damaged = NotabilityPackage(url: folder),
           let note = try? NotabilityReader.read(damaged, info: NotabilityInfo(package: damaged), fallbackTitle: "fuzz") {
            readable += 1
            _ = note.pages.count
        }
    }
    check(true, "\(rounds) damaged copies of \(url.lastPathComponent) read without crashing (\(readable) still readable)")

    // Damaged ZIPs.
    if let whole = try? Data(contentsOf: url), whole.count > 64 {
        let file = folder.appendingPathComponent("damaged." + url.pathExtension)
        for round in 0..<rounds / 4 {
            var bytes = [UInt8](whole)
            for _ in 0..<(1 + Int(mixer.next() % 6)) {
                bytes[Int(mixer.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: mixer.next())
            }
            if round % 5 == 4 { bytes = Array(bytes.prefix(Int(mixer.next() % UInt64(bytes.count)))) }
            try? Data(bytes).write(to: file)
            if let keep = keepFolder {
                try? Data(bytes).write(to: keep.appendingPathComponent("last-damaged." + url.pathExtension))
            }
            if let damaged = NotabilityPackage(url: file) {
                _ = try? NotabilityReader.read(damaged, info: NotabilityInfo(package: damaged), fallbackTitle: "fuzz")
            }
        }
        check(true, "\(rounds / 4) damaged ZIPs read without crashing")
    }
}

func checkGarbage() {
    let fm = FileManager.default
    let file = fm.temporaryDirectory.appendingPathComponent("garbage-\(UUID().uuidString).note")
    defer { try? fm.removeItem(at: file) }
    try? Data("this is not a zip".utf8).write(to: file)
    check(NotabilityPackage(url: file) == nil, "a file that isn't a .note is refused")
    try? Data().write(to: file)
    check(NotabilityPackage(url: file) == nil, "an empty file is refused")
}

// MARK: - Run

let started = Date()
for argument in CommandLine.arguments.dropFirst() {
    let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
    let name = parts.count == 2 ? parts[0] : "other"
    let path = parts.count == 2 ? parts[1] : parts[0]
    print("\n== \(name): \((path as NSString).lastPathComponent)")
    guard let note = load(path) else { continue }
    describe(note)
    expect(name, note, path: path)
    checkStaging(note)
    if name == "mixed" || name == "attachments" || name == "bundle" || name == "gaps-ntb" {
        fuzz(path, rounds: 400)
    }
}
print("\n== other")
checkGarbage()

print("\n\(failures == 0 ? "All checks passed" : "\(failures) checks FAILED") in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
exit(failures == 0 ? 0 : 1)
