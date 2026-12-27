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

// A selected lasso can contain multiple strokes or older, unmarked shapes. The routing
// decision only depends on whether ink is selected, and must never borrow the eraser then.
do {
    var route = PencilSqueezeRouter()
    check(route.handle(.began, hasSelection: true) == .duplicateSelection, "squeeze duplicates selected ink")
    check(route.handle(.ended, hasSelection: true) == .none, "squeeze release does not duplicate twice")
    check(route.handle(.ended, hasSelection: true) == .duplicateSelection, "release without a beginning duplicates selected ink")
    check(route.handle(.began, hasSelection: false) == .eraser(.began), "unselected squeeze borrows eraser")
    check(route.handle(.ended, hasSelection: false) == .eraser(.ended), "unselected squeeze restores tool")
    check(route.handle(.began, hasSelection: true) == .duplicateSelection, "another squeeze duplicates again")
    check(route.handle(.cancelled, hasSelection: true) == .none, "cancelled release does not duplicate twice")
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

// MARK: - Dates of imported notes (Services/ImportDates.swift)

func checkDates() {
    let calendar = Calendar.current
    let day = calendar.date(from: DateComponents(year: 2026, month: 10, day: 2))!
    check(ImportDates.titleDate("Note 2 October 2026") == day, "“Note 2 October 2026” was made on 2 Oct 2026")
    check(ImportDates.titleDate("Note 2 Oct 2026") == day, "“Note 2 Oct 2026”")
    check(ImportDates.titleDate("Note Oct 2, 2026") == day, "“Note Oct 2, 2026”")
    check(ImportDates.titleDate("Note 2 Oct 2026 at 14:05").map { calendar.component(.hour, from: $0) } == 14, "a title with a time keeps it")
    check(ImportDates.titleDate("Lecture 3 – Organic") == nil, "an ordinary title has no date")
    check(ImportDates.titleDate("Notes on the 2026 syllabus") == nil, "a title that only mentions a year has no date")

    // Sorting by the date in the title (Library › Sort › Date in Title).
    func on(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    let madeOn = on(2026, 10, 5, 9)
    check(ImportDates.dateInTitle("Note 2 October 2026") == day, "sort: “Note 2 October 2026”")
    check(ImportDates.dateInTitle("2nd of October 2026 – electric fields") == day, "sort: a date at the start")
    check(ImportDates.dateInTitle("Physics CW 2 Oct", made: madeOn) == day, "sort: no year, so the one nearest when it was made")
    check(ImportDates.dateInTitle("HW 30 Dec", made: on(2027, 1, 2)) == on(2026, 12, 30), "sort: no year, last year when that's nearer")
    check(ImportDates.dateInTitle("CW 2 Oct") == nil, "sort: no year and no idea when it was made, no date")
    check(ImportDates.dateInTitle("Oct 2, 2026 at 2:05 pm").map { calendar.component(.hour, from: $0) } == 14, "sort: a time in the title")
    check(ImportDates.dateInTitle("HW 2/10/26", dayFirst: true) == day, "sort: 2/10/26 written day first")
    check(ImportDates.dateInTitle("HW 10/2/26", dayFirst: false) == day, "sort: 10/2/26 written month first")
    check(ImportDates.dateInTitle("Notes 25/10/2026", dayFirst: false) == on(2026, 10, 25), "sort: 25 can only be the day")
    check(ImportDates.dateInTitle("2026-10-02 lesson") == day, "sort: 2026-10-02")
    check(ImportDates.dateInTitle("WPH11 June 2019") == on(2019, 6, 1), "sort: a past paper's session, the 1st of the month")
    check(ImportDates.dateInTitle("Note 31 February 2026") == nil, "sort: not a real day")
    for plain in ["WMA11/01 Pure 1", "Lecture 3 – Organic", "Exercise 3.4.12", "Unit 1 marks", "Topic 5 may help", "Q3/4 and 11/01"] {
        check(ImportDates.dateInTitle(plain, made: madeOn) == nil, "sort: “\(plain)” has no date")
    }

    let base = Date(timeIntervalSince1970: 1_790_000_000)
    let made = (0..<8).map { base.addingTimeInterval(-Double($0) * 9 * 86_400) }
    let stamped = (0..<8).map { ImportDates.DatedNote(modified: base.addingTimeInterval(Double($0) * 3), created: made[$0]) }
    check(ImportDates.stamped(stamped).allSatisfy { $0 }, "8 old notes \u{201C}changed\u{201D} 3 s apart were stamped")
    let edited = (0..<8).map { ImportDates.DatedNote(modified: base.addingTimeInterval(Double($0) * 300), created: made[$0]) }
    check(!ImportDates.stamped(edited).contains(true), "notes edited 5 minutes apart are real edits")
    let few = (0..<4).map { ImportDates.DatedNote(modified: base.addingTimeInterval(Double($0)), created: made[$0]) }
    check(!ImportDates.stamped(few).contains(true), "4 notes changed together aren't enough to call it stamping")
    let sameWeek = (0..<8).map { ImportDates.DatedNote(modified: base.addingTimeInterval(Double($0) * 3), created: base.addingTimeInterval(-3_600)) }
    check(!ImportDates.stamped(sameWeek).contains(true), "notes all made the same day can change together")

    let created = base.addingTimeInterval(-90 * 86_400)
    check(ImportDates.lastWritten(notabilityDate: nil, ink: nil, created: created, title: "Organic", fallback: base) == created,
          "a stamped note with no ink times: the day it was made")
    let ink = base.addingTimeInterval(-10 * 86_400)
    check(ImportDates.lastWritten(notabilityDate: nil, ink: ink, created: created, title: "Organic", fallback: base) == ink,
          "a stamped note: its newest ink")
    check(ImportDates.lastWritten(notabilityDate: created, ink: nil, created: created, title: "Note 2 October 2026", fallback: base) >= day,
          "never before the day in its title")
    check(ImportDates.lastWritten(notabilityDate: Date().addingTimeInterval(86_400), ink: nil, created: nil, title: nil, fallback: base) <= Date(),
          "never in the future")
}

// MARK: - Study time and AFK (Editor/StudyTime.swift)

func checkAway() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Nicosia")!
    func local(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    let midnight = local(11, 9)
    let split = ActivityStore.dayAmounts(seconds: 120, endingAt: midnight.addingTimeInterval(60).timeIntervalSinceReferenceDate, calendar: calendar)
    check(split["2026-11-08"] == 60 && split["2026-11-09"] == 60, "daily time splits a reading pause across midnight")
    let exact = ActivityStore.dayAmounts(seconds: 30, endingAt: midnight.timeIntervalSinceReferenceDate, calendar: calendar)
    check(exact["2026-11-08"] == 30 && exact["2026-11-09"] == nil, "time ending exactly at midnight belongs to the previous day")
    for (month, day, hours) in [(3, 29, 23), (10, 25, 25)] {
        let start = local(month, day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let amounts = ActivityStore.dayAmounts(seconds: end.timeIntervalSince(start), endingAt: end.timeIntervalSinceReferenceDate, calendar: calendar)
        check(amounts.count == 1 && amounts.values.first == Double(hours * 3600), "daily time handles a \(hours)-hour daylight-saving day")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let paths = NotePaths(dir: dir)
    let page = UUID()
    let activity = ActivityStore(paths: paths)
    let tracker = EngagementTracker(activity: activity)
    let start = 800_000_000.0
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }

    tracker.note(.writing, pageID: page, now: start)
    tracker.note(.writing, pageID: page, now: start + 120)
    check(activity.awaySeconds(for: page) == 0, "AFK: a 2-minute pause you carry on from isn't AFK")
    check(near(activity.seconds(for: page), 120), "AFK: … it counts as studying")
    tracker.note(.writing, pageID: page, now: start + 720)
    check(near(activity.awaySeconds(for: page), 570), "AFK: 10 minutes away is 9½ minutes AFK (\(activity.awaySeconds(for: page)))")
    check(near(activity.seconds(for: page), 150), "AFK: … and its first 30 seconds count as studying")
    tracker.pause(now: start + 810)
    check(near(activity.totalAwaySeconds, 630), "AFK: leaving 1½ minutes after the last stroke adds a minute")
    tracker.pause(now: start + 5_000)
    check(near(activity.totalAwaySeconds, 630), "AFK: time with the note closed isn't AFK")
    tracker.note(.reading, pageID: page, now: start + 6_000)
    check(near(activity.totalAwaySeconds, 630), "AFK: coming back to the note isn't AFK either")

    activity.save(wait: true)
    let reopened = ActivityStore(paths: paths)
    check(near(reopened.totalAwaySeconds, 630), "AFK: the tally is saved with the note")
    check(near(reopened.seconds(for: page), activity.seconds(for: page)), "AFK: study time still saves alongside it")

    // A note from before AFK was kept still loads, and starts its tally.
    let oldDir = FileManager.default.temporaryDirectory.appendingPathComponent("away-old-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
    let oldPaths = NotePaths(dir: oldDir)
    let old = #"{"version":2,"pages":{"\#(page.uuidString)":{"seconds":50,"last":5,"sessions":1}},"days":{"2026-10-01":50}}"#
    try? Data(old.utf8).write(to: ActivityStore.url(for: oldPaths))
    let upgraded = ActivityStore(paths: oldPaths)
    check(near(upgraded.seconds(for: page), 50) && upgraded.totalAwaySeconds == 0, "AFK: an older note's study time loads")
    upgraded.addAway(40, to: page, at: start)
    upgraded.save(wait: true)
    let again = ActivityStore(paths: oldPaths)
    check(near(again.seconds(for: page), 50) && near(again.totalAwaySeconds, 40), "AFK: … and keeps it when AFK is added")

    // Reopening must see a queued save even when there are no newer deltas to save.
    again.add(10, to: page, at: start + 10)
    again.save()
    again.save(wait: true)
    let quickReopen = ActivityStore(paths: oldPaths)
    check(near(quickReopen.totalSeconds, 60), "daily time: close waits for an earlier queued save")
    quickReopen.add(10, to: page, at: start + 20)
    quickReopen.save(wait: true)
    quickReopen.add(10, to: page, at: start + 30)
    quickReopen.save(wait: true)
    // Let the older completion callbacks arrive after the newer save.
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    check(near(quickReopen.totalSeconds, 80), "daily time: older save callbacks cannot replace newer totals")
    let finalReopen = ActivityStore(paths: oldPaths)
    check(near(finalReopen.totalSeconds, 80), "daily time: rapid saves do not double-count after reopening")
    check(near(finalReopen.days.values.reduce(0, +), 80), "daily time: per-day and per-page totals agree")

    let midnightDir = dir.appendingPathComponent("midnight", isDirectory: true)
    try? FileManager.default.createDirectory(at: midnightDir, withIntermediateDirectories: true)
    let midnightPaths = NotePaths(dir: midnightDir)
    let midnightActivity = ActivityStore(paths: midnightPaths)
    let reading = EngagementTracker(activity: midnightActivity)
    let localMidnight = Calendar.current.startOfDay(for: Date())
    let boundary = localMidnight.timeIntervalSinceReferenceDate
    reading.note(.readingPDF, pageID: page, now: boundary - 60)
    reading.flush(now: boundary - 20)
    reading.note(.readingPDF, pageID: page, now: boundary + 60)
    midnightActivity.save(wait: true)
    let midnightReopen = ActivityStore(paths: midnightPaths)
    check(near(midnightReopen.days[ActivityStore.dayKey(localMidnight.addingTimeInterval(-1))] ?? 0, 60)
        && near(midnightReopen.days[ActivityStore.dayKey(localMidnight)] ?? 0, 60),
        "daily time: a confirmed reading pause saves 60 seconds on each side of midnight")
}

// MARK: - Speedrun (Model/Models.swift): each page's own time

func checkSpeedrun() {
    let cover = UUID(), first = UUID(), second = UUID()
    let started = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var run = Speedrun(started: started, marksPerMinute: 2, pages: [
        Speedrun.PageMarks(page: cover, marks: 0, before: 0),
        Speedrun.PageMarks(page: first, marks: 4, before: 100),
        Speedrun.PageMarks(page: second, marks: 6, before: 0),
    ], vaultMinutes: 60)
    let all: Set<UUID> = [cover, first, second]
    check(run.allowance(run.pages[1]) == 120, "speedrun: 4 marks at 2 a minute gets 2 minutes")
    var seconds: [UUID: Double] = [cover: 5_000, first: 100 + 119, second: 30]
    check(run.due { seconds[$0] ?? 0 }.isEmpty, "speedrun: 1:59 on a 2-minute page, still open; the cover never locks")
    check(run.left(run.pages[2], pageSeconds: 30) == 150, "speedrun: page 3 only used its own 30 s (2:30 left of 3:00)")
    seconds[first] = 220
    check(run.due { seconds[$0] ?? 0 } == [first], "speedrun: 2:00 on it and it locks, whatever the clock says")
    let locked = started.addingTimeInterval(3 * 3_600)
    run.pages[1].vaulted = locked
    check(run.vaulted(at: locked.addingTimeInterval(59 * 60)) == [first], "speedrun: it stays locked for the vault time")
    check(run.vaulted(at: locked.addingTimeInterval(61 * 60)).isEmpty, "speedrun: … then opens again")
    check(run.due { seconds[$0] ?? 0 }.isEmpty, "speedrun: … and doesn't lock a second time")
    check(!run.isOver(at: locked.addingTimeInterval(61 * 60), pagesInNote: all), "speedrun: not over while a page still has time")
    run.pages[2].vaulted = locked
    check(run.isOver(at: locked.addingTimeInterval(61 * 60), pagesInNote: all), "speedrun: over once every timed page has had its time")
    check(run.isOver(at: locked, pagesInNote: [cover]), "speedrun: deleted pages don't keep it going")
    let old = try? JSONDecoder().decode(Speedrun.self, from: Data(#"{"started":0,"marksPerMinute":1,"vaultMinutes":30,"pages":[{"page":"\#(first.uuidString)","marks":3}]}"#.utf8))
    check(old?.pages.first?.marks == 3 && old?.pages.first?.before == nil, "speedrun: a run saved by an older Inkwell still loads")
}

// MARK: - Past papers (Services/PastPaperSorter.swift)

/// Runs an async check from this (synchronous) test runner.
final class Box<T>: @unchecked Sendable {
    var value: T?
}

func wait<T>(_ work: @escaping () async -> T) -> T {
    let box = Box<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

func pdf(_ draw: @escaping (CGRect) -> Void) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("paper-\(UUID().uuidString).pdf")
    let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
        context.beginPage()
        draw(page)
    }
    try? data.write(to: url)
    return url
}

func checkPastPapers() {
    let chem = PastPaperSorter.module(in: "Pearson Edexcel International Advanced Level\nPaper Reference WCH11/01")
    check(chem?.code == "WCH11" && chem?.course == "Chemistry" && chem?.subjectName == "AS U1 PP", "WCH11/01: Chemistry AS U1 PP (\(chem?.subjectName ?? "-"))")
    check(PastPaperSorter.module(in: "wma 11")?.unit == "P1", "handwritten “wma 11”: Pure 1")
    check(PastPaperSorter.module(in: "(WPH14)").map { $0.unit + " " + $0.level } == "U4 A2", "WPH14: physics unit 4, A2")
    check(PastPaperSorter.module(in: "WFM01/01")?.course == "Further Maths", "WFM01: further maths FP1")
    check(PastPaperSorter.module(in: "WME02")?.unit == "M2", "WME02: mechanics 2")
    check(PastPaperSorter.module(in: "WCHI1/0I")?.code == "WCH11", "read as WCHI1 (an I for a 1): still WCH11")
    check(PastPaperSorter.module(in: "WCH07") == nil && PastPaperSorter.module(in: "WCH17") == nil, "no unit 7")
    check(PastPaperSorter.module(in: "Send me an EMAIL with WMAIL") == nil, "words aren't codes")

    let ids = (0..<6).map { _ in UUID() }
    let subjects = [
        PastPaperSorter.Subject(id: ids[0], name: "U1 Notes", dividers: ["Chemistry"]),
        PastPaperSorter.Subject(id: ids[1], name: "AS U1 PP", dividers: ["Chemistry"]),
        PastPaperSorter.Subject(id: ids[2], name: "U1 PP", dividers: ["Physics"]),
        PastPaperSorter.Subject(id: ids[3], name: "Past Papers", dividers: ["Maths", "P1"]),
        PastPaperSorter.Subject(id: ids[4], name: "P1 PP", dividers: ["Chem"]),
        PastPaperSorter.Subject(id: ids[5], name: "Unit 2 past papers", dividers: ["Chem", "AS"])
    ]
    func best(_ code: String) -> UUID? {
        PastPaperSorter.module(in: code).flatMap { PastPaperSorter.bestSubject(for: $0, among: subjects) }
    }
    check(best("WCH11") == ids[1], "WCH11 goes in Chemistry › AS U1 PP, not U1 Notes or Physics › U1 PP")
    check(best("WPH11") == ids[2], "WPH11 goes in Physics › U1 PP")
    check(best("WMA11") == ids[3], "WMA11 goes in Maths › P1 › Past Papers (not Chem › P1 PP)")
    check(best("WCH12") == ids[5], "WCH12 goes in Chem › AS › Unit 2 past papers")
    check(best("WCH14") == nil, "WCH14 has no subject yet (one is made)")
    check(PastPaperSorter.courseDivider(for: PastPaperSorter.module(in: "WCH14")!, among: [(id: ids[0], name: "Physics"), (id: ids[1], name: "Chem")]) == ids[1],
          "a new chemistry subject goes in your Chem divider")

    let printed = pdf { _ in
        ("Pearson Edexcel International Advanced Level\nChemistry\nPaper Reference WCH13/01" as NSString)
            .draw(at: CGPoint(x: 60, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
    }
    defer { try? FileManager.default.removeItem(at: printed) }
    check(wait { await PastPaperSorter.module(inPDFAt: printed) }?.code == "WCH13", "a printed paper's code is read from its text")

    // A scan: the code is only in a picture of the page.
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 300)).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 300))
        ("WPH12/01" as NSString).draw(at: CGPoint(x: 60, y: 90), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 90)])
    }
    let scanned = pdf { page in picture.draw(in: CGRect(x: 40, y: 60, width: page.width - 80, height: (page.width - 80) / 3)) }
    defer { try? FileManager.default.removeItem(at: scanned) }
    let read = wait { await PastPaperSorter.module(inPDFAt: scanned) }
    check(read?.code == "WPH12", "a scanned paper's code is read off the page (\(read?.code ?? "nothing read"))")
}

// MARK: - Marks on exam pages (PaperMarks, for speedruns)

func checkMarks() {
    let page1 = """
    Answer ALL questions.
    The total mark for this paper is 75.
    """
    let page2 = """
    1 (a) State what is meant by the term relative atomic mass.
    ..........................................................................................................
    (2)
    (b) Calculate the amount of f(2) in moles. ........................... (3)
    (Total for Question 1 = 5 marks)
    """
    let page3 = "2 Describe the test for chloride ions. [4]\n(Total for Question 2 = 4 marks)"
    let count = PaperMarks.count(pages: [page1, page2, page3])
    check(count.perPage == [0, 5, 4], "part marks per page: 0, 5, 4 (\(count.perPage))")
    check(count.paperTotal == 75, "the paper's own total: 75")
    let totalsOnly = PaperMarks.count(pages: ["(Total for Question 1 = 6 marks)", "(Total for question 2 is 9 marks)"])
    check(totalsOnly.perPage == [6, 9], "question totals when there are no part marks (\(totalsOnly.perPage))")
    // Multiple choice (only a total) on one page, then written questions with part marks.
    let mixed = PaperMarks.count(pages: [
        "1 Which of these is a vector?\nA mass\nB weight\n(Total for Question 1 = 1 mark)\n2 Which…\n(Total for Question 2 = 1 mark)",
        "11 (a) Calculate the speed.\n.......... (3)\n(b) Explain.\n(2)\n(Total for Question 11 = 5 marks)"
    ])
    check(mixed.perPage == [2, 5], "multiple choice counts next to part marks: 2, 5 (\(mixed.perPage))")
    let missing = PaperMarks.count(pages: ["12 (a) Show that…\n(2)", "(b) Hence…\n(Total for Question 12 = 6 marks)"])
    check(missing.perPage == [2, 4], "a part mark the page didn't show goes with the total: 2, 4 (\(missing.perPage))")
}

/// Real past papers (downloaded by the workflow, not kept in the repo), read with PDFKit like
/// the app does: the marks must add up to the total printed on the front.
func checkRealPapers(_ folder: String) {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".pdf") }.sorted()
    check(!files.isEmpty, "real papers to read in \(folder)")
    for file in files {
        guard let document = PDFDocument(url: URL(fileURLWithPath: folder).appendingPathComponent(file)) else {
            check(false, "\(file) opens")
            continue
        }
        let texts = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        let count = PaperMarks.count(pages: texts)
        let total = count.perPage.reduce(0, +)
        check(count.paperTotal != nil && count.paperTotal == total,
              "\(file): \(total) marks, the paper says \(count.paperTotal.map(String.init) ?? "nothing") (\(count.perPage))")
    }
}

// MARK: - Topical worksheets

func checkTopicalQuestions() {
    let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
    let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
    func text(_ value: String, _ x: CGFloat, _ y: CGFloat) {
        (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
    }
    func meta(_ title: String) -> NoteMeta {
        NoteMeta(id: UUID(), title: title, createdAt: Date(), modifiedAt: Date(), folderID: nil,
                 isFavorite: false, paperStyle: .blank, paperColor: .white, pageSize: .a4,
                 pages: [], objects: [])
    }
    let first = meta("Paper A")
    let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
        context.beginPage()
        text("Answer all questions", 60, 50)
        text("1 Find the derivative.", 60, 100)
        text("(Total for Question 1 = 3 marks)", 250, 220)
        text("2", 60, 350) // a standalone question number, as PDFKit often extracts it
        text("A question continuing onto the next page.", 85, 350)
        text("(a) First part", 85, 380)
        context.beginPage()
        text("2 (continued)", 60, 80)
        text("(b) Second part", 85, 120)
        text("(Total for Question 2 = 8 marks)", 250, 500)
        text("3 A multiple choice question", 60, 620)
        text("(Total for Question 3 = 1 mark)", 250, 740)
    }
    guard let document = PDFDocument(data: data) else { check(false, "topical fixture opens"); return }
    let questions = TopicalQuestions.detect(in: document, note: first)
    check(questions.map(\.label) == ["Question 1", "Question 2", "Question 3"], "detects whole questions, including a standalone number")
    check(questions.map { $0.portions.count } == [1, 2, 1], "question spanning pages keeps both portions, without duplicating its continuation")
    guard questions.count == 3 else { return }
    check(questions[0].portions[0].bottom < questions[1].portions[0].top, "two questions sharing a page have separate crops")
    check(questions[1].portions[0].bottom == 1 && questions[1].portions[1].top == 0, "a multi-page question keeps the end and start of its continuation pages")

    let scanImage = UIGraphicsImageRenderer(bounds: bounds).image { context in
        UIColor.white.setFill()
        context.cgContext.fill(bounds)
        let scanFont: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.black
        ]
        ("1. A particle moves along a straight line." as NSString)
            .draw(at: CGPoint(x: 55, y: 120), withAttributes: scanFont)
        ("(Total for Question 1 is 4 marks)" as NSString)
            .draw(at: CGPoint(x: 170, y: 550), withAttributes: scanFont)
    }
    let scanPDF = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
        context.beginPage()
        scanImage.draw(in: bounds)
    }
    if let imageOnlyPaper = PDFDocument(data: scanPDF) {
        check((imageOnlyPaper.page(at: 0)?.string ?? "").isEmpty, "OCR fixture has no PDF text layer")
        let recovered = TopicalQuestions.detect(in: imageOnlyPaper, note: meta("Scanned paper"))
        check(recovered.map(\.label) == ["Question 1"], "OCR detects an image-only question")
        if let crop = recovered.first?.portions.first {
            check(crop.top < 0.18 && crop.top > 0.08 && crop.bottom > 0.65 && crop.bottom < 0.78,
                  "OCR crop uses the rendered page coordinates")
        }
    } else { check(false, "OCR fixture opens") }

    let other = meta("Paper B")
    let otherData = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
        context.beginPage()
        text("1 A question from another paper", 60, 100)
        text("(Total for Question 1 is 4 marks)", 250, 300)
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("topical-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.pdf"), b = dir.appendingPathComponent("b.pdf")
        try data.write(to: a)
        try otherData.write(to: b)
        let otherQuestions = TopicalQuestions.detect(in: PDFDocument(data: otherData)!, note: other)
        check(otherQuestions.count == 1, "recognises the 'is' question-total variant")
        guard let otherQuestion = otherQuestions.first else { return }
        let sources = [first.id: a, other.id: b]
        let selected = [questions[2], questions[1], otherQuestion]
        let output = try TopicalQuestions.pdf(questions: selected, sources: sources, title: "Practice")
        let result = PDFDocument(data: output)!
        check(result.pageCount == 4, "cross-paper worksheet contains only the four selected portions")
        check(result.page(at: 0)?.string?.contains("1. Question 3") == true, "worksheet preserves the chosen question order")
        check(result.page(at: 3)?.string?.contains("Paper B") == true, "worksheet labels the other source paper")
        check(near(result.page(at: 0)!.bounds(for: .mediaBox).width, 595), "worksheet is writable A4 paper")
        check(try Data(contentsOf: a) == data, "assembling questions leaves the original paper unchanged")
        do {
            _ = try TopicalQuestions.pdf(questions: selected, sources: [first.id: a], title: "Practice")
            check(false, "missing source rejects the entire worksheet")
        } catch { check(true, "missing source rejects the entire worksheet") }
        var invalid = otherQuestion
        invalid.portions = [QuestionPortion(page: 0, top: 0.8, bottom: 0.2)]
        do {
            _ = try TopicalQuestions.pdf(questions: [invalid], sources: sources, title: "Practice")
            check(false, "an inverted crop is rejected")
        } catch { check(true, "an inverted crop is rejected") }

        // Image-only papers still support manually selected regions; rotation is respected.
        let scanData = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            context.cgContext.setFillColor(UIColor.blue.cgColor)
            context.cgContext.fill(CGRect(x: 50, y: 100, width: 150, height: 150))
        }
        let scan = PDFDocument(data: scanData)!
        scan.page(at: 0)!.rotation = 90
        check(TopicalQuestions.detect(in: scan, note: other).isEmpty, "scans fall back to manual selection")
        let scannedURL = dir.appendingPathComponent("scan.pdf")
        check(scan.write(to: scannedURL), "rotated scan fixture writes")
        let manual = TopicalQuestion(id: "manual", noteID: other.id, paperTitle: "Scan", label: "My question",
                                     portions: [QuestionPortion(page: 0, top: 0.1, bottom: 0.9)])
        let manualData = try TopicalQuestions.pdf(questions: [manual], sources: [other.id: scannedURL], title: "Scan practice")
        check(PDFDocument(data: manualData)?.pageCount == 1, "manual cropping accepts image-only and rotated pages")
    } catch { check(false, "topical worksheet: \(error)") }
}

// MARK: - Energy policy and subject ordering

func checkEnergyAndOrdering() {
    for active in [false, true] {
        for lowPower in [false, true] {
            for hot in [false, true] {
                for writing in [false, true] {
                    let state = EnergyState(isActive: active, lowPower: lowPower, hot: hot, writing: writing)
                    if !active {
                        check(!state.allowsRecognition(urgent: false) && !state.allowsRecognition(urgent: true), "no OCR when the app is inactive")
                    } else if lowPower || hot || writing {
                        check(!state.allowsAutomaticWork && state.allowsRecognition(urgent: true), "deferred maintenance still permits an explicit foreground search")
                    } else {
                        check(state.allowsAutomaticWork, "maintenance resumes when active, cool and not writing")
                    }
                }
            }
        }
    }
    let divider = UUID(), otherDivider = UUID()
    let a = Folder(id: UUID(), name: "A", colorIndex: 0, dividerID: divider)
    let other = Folder(id: UUID(), name: "Other", colorIndex: 1, dividerID: otherDivider)
    let b = Folder(id: UUID(), name: "B", colorIndex: 2, dividerID: divider)
    let c = Folder(id: UUID(), name: "C", colorIndex: 3, dividerID: divider)
    let original = [a, other, b, c]
    let handles = SubjectOrdering.reordering(original, in: divider, from: IndexSet(integer: 0), to: 3)
    check(handles.map(\.name) == ["B", "Other", "C", "A"], "reorder handles move to the final slot while preserving another divider's position")
    let handleMulti = SubjectOrdering.reordering(original, in: divider, from: IndexSet([0, 2]), to: 3)
    check(handleMulti.filter { $0.dividerID == divider }.map(\.name) == ["B", "A", "C"], "reorder handles support multiple selected offsets")
    let above = SubjectOrdering.moving(original, ids: [c.id], into: divider, before: a.id)
    check(above.filter { $0.dividerID == divider }.map(\.name) == ["C", "A", "B"], "subjects reorder within their divider")
    check(above.filter { $0.dividerID == otherDivider } == [other], "reordering preserves other dividers")
    let bottom = SubjectOrdering.moving(above, ids: [c.id], into: divider)
    check(bottom.filter { $0.dividerID == divider }.map(\.name) == ["A", "B", "C"], "subjects can move to the bottom")
    let across = SubjectOrdering.moving(original, ids: [other.id], into: divider, before: b.id)
    check(across.filter { $0.dividerID == divider }.map(\.name) == ["A", "Other", "B", "C"], "cross-divider drops use the requested insertion position")
    let multi = SubjectOrdering.moving(original, ids: [c.id, a.id, a.id], into: otherDivider, before: other.id)
    check(multi.filter { $0.dividerID == otherDivider }.map(\.name) == ["A", "C", "Other"], "multiple subjects keep their relative order without duplicates")
    check(SubjectOrdering.moving(original, ids: [a.id], into: divider, before: a.id) == original, "dropping a subject on itself is harmless")
    do {
        let data = try NoteJSON.encoder.encode(across)
        check(try NoteJSON.decoder.decode([Folder].self, from: data) == across, "subject order survives saving and reloading")
    } catch { check(false, "subject order roundtrip: \(error)") }
}

// MARK: - Run

let started = Date()
var paperFolder: String?
for argument in CommandLine.arguments.dropFirst() {
    let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
    let name = parts.count == 2 ? parts[0] : "other"
    let path = parts.count == 2 ? parts[1] : parts[0]
    if name == "papers" {
        paperFolder = path
        continue
    }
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
print("\n== dates")
checkDates()
print("\n== AFK")
checkAway()
print("\n== speedrun")
checkSpeedrun()
print("\n== past papers")
checkPastPapers()
print("\n== marks")
checkMarks()
print("\n== topical questions")
checkTopicalQuestions()
print("\n== question topics")
do {
    let catalog = ModuleTopicCatalog.mechanics2
    check(Set(catalog.suggestions(for: "Find the centre of mass of a lamina suspended in equilibrium.")) == Set(["centres-of-mass", "rigid-body-statics"]), "M2 questions can belong to centres of mass AND statics")
    check(catalog.suggestions(for: "A particle has mass 2 kg.").isEmpty, "generic mass alone does not imply centres of mass")
    let question = TopicalQuestion(id: "q1", noteID: UUID(), paperTitle: "M2", label: "Question 1", portions: [QuestionPortion(page: 0)])
    let response = TopicClassification(catalog: catalog, assignments: [.init(id: "q1", topicIDs: ["centres-of-mass", "rigid-body-statics"], needsReview: false)])
    let tagged = try response.applying(to: [question], moduleCode: "WME02")
    check(tagged[0].topicIDs.count == 2, "classifier keeps multiple topics instead of just one")
    var expandedCatalog = catalog
    expandedCatalog.topics.append(QuestionTopic(id: "angular-momentum", name: "Angular momentum", keywords: []))
    let expanded = TopicClassification(catalog: expandedCatalog, assignments: [
        .init(id: "q1", topicIDs: ["rigid-body-statics", "angular-momentum"], needsReview: false)
    ])
    let merged = try expanded.preservingCatalog(catalog)
    let expandedTags = try merged.applying(to: [question], moduleCode: "WME02")
    check(merged.catalog.topics.last?.scope != nil && expandedTags[0].topicIDs.count == 2,
          "Codex can append a suggested topic and assign it alongside existing topics")
    var incremental = question
    incremental.text = String(repeating: "A particle moves with constant acceleration. ", count: 6)
    check(!incremental.requiresVisualContext, "complete text avoids an unnecessary image upload")
    incremental.text += " Use the graph shown."
    check(incremental.requiresVisualContext, "graph questions request visual context")
    incremental.contentSignature = "v1"
    incremental.classificationSignature = "v1"
    check(incremental.hasCurrentClassification, "completed question can be resumed without reclassification")
    incremental.contentSignature = "v2"
    check(!incremental.hasCurrentClassification, "changed question is queued again")
    incremental.topicIDs = ["mass", "statics"]
    check(incremental.matchesAllTopics(["mass", "statics"]) && !incremental.matchesAllTopics(["mass", "energy"]),
          "combined browsing requires every selected topic")
    var reviewed = question
    reviewed.topicIDs = ["kinematics"]; reviewed.topicsReviewed = true; reviewed.topicSource = "Reviewed"
    check(try response.applying(to: [reviewed], moduleCode: "WME02")[0].topicIDs == ["kinematics"], "manual corrections survive reclassification")
    let difficultyResponse = TopicClassification(catalog: catalog, assignments: [
        .init(id: "q1", topicIDs: ["centres-of-mass"], needsReview: false, difficulty: "hard")
    ])
    let rated = try difficultyResponse.applying(to: [reviewed], moduleCode: "WME02")[0]
    check(rated.difficulty == "hard" && rated.topicsReviewed && rated.topicIDs == ["kinematics"],
          "Codex rates difficulty independently of reviewed topics and examiner evidence")
    let decoded = try JSONDecoder().decode(TopicalQuestion.self, from: JSONEncoder().encode(reviewed))
    check(decoded.topicsReviewed && decoded.topicIDs == reviewed.topicIDs, "topic corrections persist through JSON")
    do {
        let bad = TopicClassification(catalog: catalog, assignments: [.init(id: "wrong-question", topicIDs: ["kinematics"], needsReview: false)])
        _ = try bad.applying(to: [question], moduleCode: "WME02")
        check(false, "unknown classifier question rejected")
    } catch { check(true, "unknown classifier question rejected") }
    do {
        let bad = TopicClassification(catalog: catalog, assignments: [.init(id: "q1", topicIDs: ["invented-topic"], needsReview: false)])
        _ = try bad.applying(to: [question], moduleCode: "WME02")
        check(false, "unknown classifier topic rejected")
    } catch { check(true, "unknown classifier topic rejected") }
    let nativeRequest = TopicClassifierRequest(catalog: catalog, paperTitle: "M2",
        questions: [.init(id: "q1", label: "Question 1", text: "A lamina hangs in equilibrium.")],
        pictures: [.init(questionID: "q1", page: 1, jpeg: "/9j/2Q==")])
    let nativeInput = try NativeCodexProtocol.input(for: nativeRequest)
    check(nativeInput.count == 2 && nativeInput[1]["type"] as? String == "image", "native classifier sends diagrams separately from question text")
    let nativePrompt = nativeInput[0]["text"] as? String ?? ""
    check(nativePrompt.contains("q1") && !nativePrompt.contains("/9j/2Q=="), "native prompt retains image provenance without duplicating image bytes")
    let nativeResult = try NativeCodexProtocol.decode(String(decoding: JSONEncoder().encode(response), as: UTF8.self), for: nativeRequest)
    check(nativeResult.assignments[0].topicIDs.count == 2, "native structured response keeps all applicable topics")
    do {
        var changed = response
        changed.catalog.topics[0].name = "Unexpected replacement"
        _ = try NativeCodexProtocol.decode(String(decoding: JSONEncoder().encode(changed), as: UTF8.self), for: nativeRequest)
        check(false, "native classifier cannot rename the saved catalog")
    } catch { check(true, "native classifier cannot rename the saved catalog") }
    do {
        var foreign = nativeRequest
        foreign.pictures[0].questionID = "foreign-question"
        _ = try NativeCodexProtocol.input(for: foreign)
        check(false, "native classifier rejects pictures belonging to other questions")
    } catch { check(true, "native classifier rejects pictures belonging to other questions") }
    do {
        var duplicate = nativeRequest
        duplicate.questions.append(duplicate.questions[0])
        _ = try NativeCodexProtocol.input(for: duplicate)
        check(false, "native classifier rejects duplicate question IDs")
    } catch { check(true, "native classifier rejects duplicate question IDs") }
    let legacy = Data("{\"id\":\"\(UUID().uuidString)\",\"name\":\"Old subject\",\"colorIndex\":0}".utf8)
    check(try JSONDecoder().decode(Folder.self, from: legacy).topicCatalog == nil, "old subject metadata loads without a topic catalog")
} catch { check(false, "question topic indexing: \(error)") }
print("\n== energy and subject ordering")
print("\n== PC connection boundaries")
for address in ["http://192.168.1.185:8766", "10.2.3.4:8766", "http://172.31.2.1:8766"] {
    do { _ = try PCBridge.validatedAddress(address); check(true, "PC pairing accepts a private Wi-Fi address") }
    catch { check(false, "PC pairing rejected a local address: \(error)") }
}
for address in ["http://example.com:8766", "http://8.8.8.8", "http://192.168.1.1/path", "http://user:pass@192.168.1.1", "http://192.168.1.1#fragment", "http://172.32.1.1", "http://192.168.01.1"] {
    do { _ = try PCBridge.validatedAddress(address); check(false, "PC pairing must reject public or ambiguous addresses") }
    catch { check(true, "PC pairing rejects public or ambiguous addresses") }
}
checkEnergyAndOrdering()
print("\n== editable photos and library search")
do {
    let page = PageInfo(id: UUID(), kind: .imported, sourcePhotoID: UUID())
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
    let fit = ImagePlacement.fit(CGSize(width: 800, height: 400), in: bounds)
    check(fit == CGRect(x: 0, y: 200, width: 400, height: 200), "Fit Page centres and preserves the aspect ratio")
    let rect = CGRect(x: 50, y: 120, width: 200, height: 100)
    let resized = ImagePlacement.resize(rect, translation: CGPoint(x: 700, y: 550), in: bounds)
    check(resized == CGSize(width: 350, height: 175), "diagonal resize stops at the page edge")
    var photo = PageObject(id: page.sourcePhotoID!, pageID: page.id, kind: .image,
                           frame: rect, text: "", fontSize: 18, colorHex: "000000")
    var note = NoteMeta(id: UUID(), title: "Mécanique", createdAt: Date(), modifiedAt: Date(), folderID: nil,
                        isFavorite: false, paperStyle: .blank, paperColor: .white, pageSize: .a4,
                        pages: [page], objects: [photo], origin: ImportOrigin(place: "Files", fileName: "WME02_01-June2024.pdf"))
    check(SearchQuery("mecanique").nameHit(in: note)?.source == .title, "title matches accents and case")
    note.title = "Moments"
    check(SearchQuery("mecanique").nameHit(in: note) == nil && SearchQuery("moments").nameHit(in: note) != nil,
          "rename takes effect immediately without changing the note date")
    check(SearchQuery("WME02 01 june 2024.pdf").nameHit(in: note)?.source == .file &&
          SearchQuery("wme0201").nameHit(in: note)?.source == .file, "original name works with and without separators")
    check(SearchQuery("WME03").nameHit(in: note) == nil && !SearchQuery.match(token: "wme03", word: "wme02"),
          "nearby paper codes stay distinct")
    let word = IndexedWord(text: "Equilibrium", rect: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
    var index = NoteSearchIndex()
    index.photos = [photo.id.uuidString: [[word]]]
    check(SearchCorpus(meta: note, index: index).bestLine(for: SearchQuery("equilibrium"))?.source == .photo,
          "text on a photo is searchable")
    photo.frame = CGRect(x: 80, y: 50, width: 120, height: 60)
    check(index.photoLines(photo).first?.first?.rect == CGRect(x: 110, y: 80, width: 60, height: 15),
          "photo highlights follow the resized and moved image")
    let paths = NotePaths(dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    paths.ensureDirectories()
    defer { try? FileManager.default.removeItem(at: paths.dir) }
    do {
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: paths.pdf) { $0.beginPage() }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 40)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 50, height: 40))
        }
        try picture.jpegData(compressionQuality: 0.9)!.write(to: paths.image(photo.id))
        try NoteJSON.encoder.encode(note).write(to: paths.meta)
        let paper = TopicalQuestions.sourceDocument(at: paths.pdf)
        let originalSize = (try Data(contentsOf: paths.pdf)).count
        check(paper?.page(at: 0)?.pageRef != nil && (paper?.dataRepresentation()?.count ?? 0) > originalSize,
              "an imported scan still produces a usable study paper")
        note.pages[0].sourcePhotoID = nil
        try NoteJSON.encoder.encode(note).write(to: paths.meta)
        let plain = TopicalQuestions.sourceDocument(at: paths.pdf)
        check((plain?.dataRepresentation()?.count ?? 0) < (paper?.dataRepresentation()?.count ?? 0),
              "later inserts are excluded from the study paper")
    } catch { check(false, "photo import fixture failed \(error)") }
}
print("\n== examiner evidence validation")
do {
    let source = URL(string: "https://qualifications.pearson.com/reports/example.pdf")!
    let identity = ExaminerReportEvidence.Identity(code: "WCH14", year: 2025, session: "October")
    let report = "Principal Examiner Feedback October 2025 WCH14. Question 19e was the most difficult question in the paper."
    let quote = "Question 19e was the most difficult question in the paper"
    check(ExaminerReportEvidence.validate(url: source, reportText: report, identity: identity, question: "19e", excerpt: quote), "matching source and quoted question evidence are accepted")
    check(!ExaminerReportEvidence.validate(url: source, reportText: report, identity: identity, question: "1", excerpt: quote), "question 1 does not match question 19e")
    let juneReport = "Principal Examiner Feedback June 2025 WCH14. Question 10 was the most difficult question in the paper."
    check(ExaminerReportEvidence.validate(url: source, reportText: juneReport, identity: .init(code: "WCH14", year: 2025, session: "Jun"), question: "10", excerpt: "Question 10 was the most difficult question in the paper"), "abbreviated June session matches a June report")
    check(!ExaminerReportEvidence.validate(url: source, reportText: report, identity: .init(code: "WCH14", year: 2024, session: "October"), question: "19e", excerpt: quote), "a different exam year is rejected")
    check(!ExaminerReportEvidence.validate(url: URL(string: "https://example.com/report.pdf")!, reportText: report, identity: identity, question: "19e", excerpt: quote), "unverified source hosts are rejected")
    check(!ExaminerReportEvidence.validate(url: source, reportText: report, identity: identity, question: "19e", excerpt: "Question 19e had the lowest success rate of all candidates"), "an invented quotation is rejected")
}
print("\n== additional module catalogues")
for code in ["WMA13", "WMA14", "WME03", "WST02"] {
    let catalog = SpecificationTopics.catalog(code: code)
    check(catalog != nil && !(catalog?.topics.isEmpty ?? true), "\(code) has a topical catalogue")
    check(catalog?.syllabusURL == ModuleTopicCatalog.mechanics2.syllabusURL, "\(code) uses the Pearson maths specification")
}
print("\n== draw and hold geometry")
do {
    let start = CGPoint(x: 10, y: 20), end = CGPoint(x: 510, y: 40)
    check(ShapeRecognizer.snappedLineEnd(from: start, to: end) == end, "long shallow lines stay near the Pencil")
    let near = CGPoint(x: 205, y: 26)
    check(ShapeRecognizer.snappedLineEnd(from: start, to: near).y == 20 &&
          ShapeRecognizer.snappedLineEnd(from: start, to: near, zoom: 2) == near, "snap distance is measured on screen")
    check(ShapeRecognizer.snappedLineEnd(from: start, to: near, adjusting: true) == near,
          "handle adjustments have a smaller capture distance")
    let free = ShapeRecognizer.recognize(ShapeRecognizer.densify([start, near], closed: false), align: false)
    check(free?.points.first == start && free?.points.last == near, "Free keeps both endpoints under the Pencil")
    var guides = ShapeAlignment()
    guides.addLine(start, end)
    check(guides.nearest(CGPoint(x: 12, y: 19), within: 3) == start &&
          guides.nearest(CGPoint(x: 15, y: 19), within: 3) == nil, "only endpoints within reach join")
    guides.addOutline(CGRect(x: 120, y: 110, width: 40, height: 60))
    let matched = guides.aligned(CGRect(x: 50, y: 52, width: 40, height: 60),
                                 by: CGVector(dx: 68, dy: 60), reach: 3)
    check(matched.delta.dx == 70 && matched.delta.dy == 58, "moving shapes can align to exact edges")
}
do {
    let line = (0...60).map { index -> CGPoint in
        let x = CGFloat(index) * 3
        return CGPoint(x: 30 + x, y: 80 + 0.045 * x + 1.1 * sin(x / 11))
    }
    let straightened = ShapeRecognizer.recognize(line)
    check(straightened?.kind == .line, "held ink straightens a slightly noisy line")
    if let first = straightened?.points.first, let last = straightened?.points.last {
        check(abs(first.y - last.y) < 0.01, "fitted line snaps to a nearby horizontal bearing")
        check(abs(InkGeometry.distance(first, last) - 180) < 3, "straightening preserves line length")
    }
    let rotation = CGAffineTransform(rotationAngle: 0.5).concatenating(CGAffineTransform(translationX: 180, y: 180))
    let roughCircle = (0...120).map { index -> CGPoint in
        let t = CGFloat(index) * .pi / 60
        let wobble = 1 + 0.035 * sin(5 * t) + 0.02 * cos(7 * t)
        return CGPoint(x: 75 * wobble * cos(t), y: 58 * wobble * sin(t)).applying(rotation)
    }
    let circle = ShapeRecognizer.recognize(roughCircle)
    check(circle?.kind == .outline && (circle?.points.count ?? 0) > 60, "an uneven oval sketch resolves to a circle")
    if let circle = circle {
        let box = ShapeRecognizer.boundingBox(circle.points)
        let center = CGPoint(x: box.midX, y: box.midY)
        let radii = circle.points.map { InkGeometry.distance($0, center) }
        check(abs(box.width - box.height) < 0.001 && (radii.max() ?? 0) - (radii.min() ?? 0) < 0.001,
              "a resolved circle has exactly one radius in every direction")
        check(InkGeometry.distance(center, CGPoint(x: 180, y: 180)) < 3, "circle fit preserves the sketch centre")
        let adjusted = ShapeRecognizer.outlineInside(circle.points, bounds: CGRect(x: 140, y: 140, width: 75, height: 95))
        let adjustedBox = ShapeRecognizer.boundingBox(adjusted)
        check(abs(adjustedBox.width - adjustedBox.height) < 0.001 && adjustedBox.width <= 75.001 &&
              adjustedBox.minX >= 139.999 && adjustedBox.minY >= 139.999 && adjustedBox.maxY <= 235.001,
              "a circle fitted to the page edge stays circular and in bounds")
    }
    let reverseCircle = ShapeRecognizer.recognize(Array(roughCircle.reversed()), align: false)
    check(reverseCircle?.kind == .outline, "circle snapping works in either drawing direction and with alignment off")
    let ellipse = (0...120).map { index -> CGPoint in
        let t = CGFloat(index) * .pi / 60
        return CGPoint(x: 88 * cos(t), y: 31 * sin(t)).applying(rotation)
    }
    check(ShapeRecognizer.recognize(ellipse) == nil, "a strongly elongated oval remains freehand")
    check(ShapeRecognizer.isLegacyOutline(ellipse), "an outline saved as an ellipse by an earlier release remains editable")

    func detectedCorners(_ outline: [CGPoint]) -> [CGPoint] {
        let ring = Array(outline.dropLast())
        return ring.indices.compactMap { i in
            let previous = ring[(i + ring.count - 1) % ring.count]
            let point = ring[i], next = ring[(i + 1) % ring.count]
            let incoming = CGVector(dx: point.x - previous.x, dy: point.y - previous.y)
            let outgoing = CGVector(dx: next.x - point.x, dy: next.y - point.y)
            let denominator = hypot(incoming.dx, incoming.dy) * hypot(outgoing.dx, outgoing.dy)
            guard denominator > 0 else { return nil }
            let cosine = (incoming.dx * outgoing.dx + incoming.dy * outgoing.dy) / denominator
            return cosine < 0.95 ? point : nil
        }
    }
    func sideLengths(_ corners: [CGPoint]) -> [CGFloat] {
        corners.indices.map { InkGeometry.distance(corners[$0], corners[($0 + 1) % corners.count]) }
    }
    func regularPolygonCheck(_ sketch: [CGPoint], expectedCorners: Int, label: String, align: Bool = false) {
        let output = ShapeRecognizer.recognize(sketch, align: align)
        let corners = detectedCorners(output?.points ?? [])
        check(output?.kind == .outline && corners.count == expectedCorners, "\(label) keeps the intended number of corners")
        guard corners.count == expectedCorners else { return }
        let sides = sideLengths(corners)
        check((sides.max() ?? 0) - (sides.min() ?? 0) < 0.001, "\(label) has equal sides")
        let expectedTurn = 2 * CGFloat.pi / CGFloat(expectedCorners)
        check(corners.indices.allSatisfy { index in
            let a = corners[(index + corners.count - 1) % corners.count]
            let b = corners[index], c = corners[(index + 1) % corners.count]
            let ax = b.x - a.x, ay = b.y - a.y, bx = c.x - b.x, by = c.y - b.y
            let turn = atan2(ax * by - ay * bx, ax * bx + ay * by)
            return abs(abs(turn) - expectedTurn) < 0.001
        }, "\(label) has equal angles")
    }
    let triangle = ShapeRecognizer.densify([CGPoint(x: 110, y: 45), CGPoint(x: 184, y: 176),
                                             CGPoint(x: 38, y: 164)], closed: true)
    regularPolygonCheck(triangle, expectedCorners: 3, label: "a rough triangle", align: true)
    regularPolygonCheck(Array(triangle.reversed()).map { $0.applying(rotation) }, expectedCorners: 3,
                        label: "a rotated triangle drawn in reverse")
    let square = ShapeRecognizer.densify([CGPoint(x: 30, y: 36), CGPoint(x: 159, y: 25),
                                          CGPoint(x: 153, y: 156), CGPoint(x: 43, y: 148)], closed: true)
    regularPolygonCheck(square, expectedCorners: 4, label: "a near-square", align: true)
    for count in [5, 6] {
        let sketch = (0..<count).map { index -> CGPoint in
            let theta = 2 * CGFloat.pi * CGFloat(index) / CGFloat(count)
            return CGPoint(x: 120 + 60 * cos(theta), y: 120 + 68 * sin(theta))
        }
        regularPolygonCheck(ShapeRecognizer.densify(sketch, closed: true), expectedCorners: count,
                            label: "a rough \(count)-sided outline")
    }
    let rectangle = ShapeRecognizer.densify([
        CGPoint(x: -90, y: 20), CGPoint(x: -90, y: -60), CGPoint(x: 90, y: -60),
        CGPoint(x: 90, y: 60), CGPoint(x: -90, y: 60)
    ], closed: true).map { $0.applying(rotation) }
    let rectangular = detectedCorners(ShapeRecognizer.recognize(rectangle)?.points ?? [])
    check(rectangular.count == 4, "a rotated rectangle can start in the middle of an edge")
    let skewedRectangle = ShapeRecognizer.densify([CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 30),
                                                    CGPoint(x: 196, y: 115), CGPoint(x: 28, y: 130)], closed: true)
    let corrected = detectedCorners(ShapeRecognizer.recognize(skewedRectangle)?.points ?? [])
    check(corrected.count == 4, "a skewed rectangle becomes a four-corner rectangle")
    for corners in [rectangular, corrected] where corners.count == 4 {
        let sides = sideLengths(corners)
        check(abs(sides[0] - sides[2]) < 0.001 && abs(sides[1] - sides[3]) < 0.001 &&
              (sides.max() ?? 0) > (sides.min() ?? 0) * 1.25, "rectangles preserve unequal adjacent sides and equal opposite sides")
        check(corners.indices.allSatisfy { index in
            let a = corners[index], b = corners[(index + 1) % 4], c = corners[(index + 2) % 4]
            let dot = (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)
            return abs(dot) < 0.001
        }, "all rectangle corners are precisely perpendicular")
    }
    let concave = ShapeRecognizer.densify([CGPoint(x: 30, y: 20), CGPoint(x: 180, y: 20),
                                           CGPoint(x: 100, y: 70), CGPoint(x: 180, y: 150),
                                           CGPoint(x: 30, y: 150)], closed: true)
    check(ShapeRecognizer.recognize(concave) == nil, "an irregular concave polygon remains freehand")
    check(ShapeRecognizer.recognize(Array(roughCircle.prefix(85))) == nil, "an open arc does not become a closed shape")
    check(ShapeRecognizer.recognize(roughCircle + Array(roughCircle.dropFirst())) == nil, "a retraced loop is not one circle")
    let points = ShapeRecognizer.densify([CGPoint(x: 10, y: 10), CGPoint(x: 190, y: 10)], closed: false)
    var stroke = InkStroke(id: UUID(), kind: .pen, style: .ballpoint, color: 0, width: 2,
                           points: points.map { InkPoint($0, pressure: 0.5) })
    check(stroke.editableShape == .line, "older generated lines can regain endpoint handles")
    stroke.shape = .line
    let moved = stroke.transformed(by: CGAffineTransform(translationX: 24, y: 40), newID: true)
    check(InkCodec.decode(InkCodec.encode([moved])) == [moved], "shape type survives duplication, movement and saving")
}
if let folder = paperFolder {
    print("\n== real papers")
    checkRealPapers(folder)
}

print("\n\(failures == 0 ? "All checks passed" : "\(failures) checks FAILED") in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
exit(failures == 0 ? 0 : 1)
