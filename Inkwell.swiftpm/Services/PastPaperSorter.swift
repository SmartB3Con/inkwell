import Foundation
import PDFKit
import UIKit
import Vision

/// Pearson Edexcel International A level papers print their module code on the front page
/// ("Paper Reference WCH11/01", "Chemistry (WCH11)"). Inkwell finds it there, in the PDF's text
/// or by reading the page (printed, scanned or handwritten, on the iPad), and files the paper
/// with that unit's past papers: maths, further maths, chemistry, physics and biology.
enum PastPaperSorter {
    struct Module: Equatable {
        /// "WCH11"
        let code: String
        /// "Chemistry"
        let course: String
        /// "AS" or "A2"
        let level: String
        /// "U1", "P1", "FP1", "M1"…
        let unit: String

        /// The subject made for it when you don't have one: "AS U1 PP".
        var subjectName: String { "\(level) \(unit) PP" }
    }

    /// One of your subjects, with the dividers it's in.
    struct Subject {
        let id: UUID
        let name: String
        let dividers: [String]
    }

    // MARK: Finding the code

    /// The module a PDF is for, from its first page (or the second, after a cover sheet).
    static func module(inPDFAt url: URL, photo: URL? = nil) async -> Module? {
        await Task.detached(priority: .userInitiated) { () -> Module? in
            guard let document = PDFDocument(url: url), document.pageCount > 0 else { return nil }
            for index in 0..<min(2, document.pageCount) {
                if let text = document.page(at: index)?.string, let module = PastPaperSorter.module(in: text) {
                    return module
                }
            }
            if let photo = photo, let image = UIImage(contentsOfFile: photo.path),
               let page = PDFPage(image: image), let text = PastPaperSorter.readText(on: page),
               let module = PastPaperSorter.module(in: text) { return module }
            // No text in it (a scan, a photo, handwriting): read the first page.
            guard let page = document.page(at: 0), let text = PastPaperSorter.readText(on: page) else { return nil }
            return PastPaperSorter.module(in: text)
        }.value
    }

    /// "WCH11/01", "wch 11", "WMA11": the first module code in some text.
    static func module(in text: String) -> Module? {
        // Reading a page can turn 1 into I or l and 0 into O.
        let pattern = #"(?<![A-Za-z])W\s?(MA|ME|ST|DM|FM|CH|PH|BI)\s?([0-9OIl|])\s?([0-9OIl|])(?![A-Za-z0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, options: [], range: range) {
            guard let letters = Range(match.range(at: 1), in: text),
                  let tens = Range(match.range(at: 2), in: text),
                  let ones = Range(match.range(at: 3), in: text),
                  text[tens].first?.isNumber == true || text[ones].first?.isNumber == true,   // not a word like "WMAIL"
                  let first = digit(text[tens]), let second = digit(text[ones]),
                  let found = module(letters: text[letters].uppercased(), number: first * 10 + second) else { continue }
            return found
        }
        return nil
    }

    private static func digit(_ text: Substring) -> Int? {
        switch text {
        case "O", "o": return 0
        case "I", "i", "l", "L", "|": return 1
        default: return Int(text)
        }
    }

    private static func module(letters: String, number: Int) -> Module? {
        let code = String(format: "W%@%02d", letters, number)
        func make(_ course: String, _ unit: String, _ level: String) -> Module {
            Module(code: code, course: course, level: level, unit: unit)
        }
        switch (letters, number) {
        case ("MA", 11): return make("Maths", "P1", "AS")
        case ("MA", 12): return make("Maths", "P2", "AS")
        case ("MA", 13): return make("Maths", "P3", "A2")
        case ("MA", 14): return make("Maths", "P4", "A2")
        case ("MA", 1): return make("Maths", "C12", "AS")
        case ("MA", 2): return make("Maths", "C34", "A2")
        case ("ME", 1...3): return make("Maths", "M\(number)", number == 1 ? "AS" : "A2")
        case ("ST", 1...3): return make("Maths", "S\(number)", number == 1 ? "AS" : "A2")
        case ("DM", 1), ("DM", 11): return make("Maths", "D1", "AS")
        case ("FM", 1...3): return make("Further Maths", "FP\(number)", number == 1 ? "AS" : "A2")
        case ("CH", _), ("PH", _), ("BI", _):
            // 11–16 (from 2018) and 01–06 (before): units 1–6, 1–3 AS.
            let unit = number > 10 ? number - 10 : number
            guard (1...6).contains(unit) else { return nil }
            let course = letters == "CH" ? "Chemistry" : (letters == "PH" ? "Physics" : "Biology")
            return make(course, "U\(unit)", unit <= 3 ? "AS" : "A2")
        default:
            return nil
        }
    }

    /// Reads the words on a page with the iPad's own text recognition (as handwriting search does).
    static func readText(on page: PDFPage) -> String? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = 1_800 / max(bounds.width, bounds.height, 1)
        let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
        guard let cgImage = image.cgImage else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: Finding the subject

    /// The subject of yours a paper goes in: past papers ("PP", "Past Papers") of its unit ("U1",
    /// "Unit 1", "P1"…), in its course (Chemistry…) when the unit could be another course's.
    /// nil: you don't have one yet.
    static func bestSubject(for module: Module, among subjects: [Subject]) -> UUID? {
        var best: (id: UUID, score: Int)?
        for subject in subjects {
            let name = normalized(subject.name)
            let path = normalized((subject.dividers + [subject.name]).joined(separator: " "))
            guard isPastPapers(path), mentionsUnit(module, in: path), !mentionsOtherCourse(module, in: path) else { continue }
            let course = mentionsCourse(module, in: path)
            if module.unit.hasPrefix("U") && !course { continue }   // U1 alone could be any science
            var score = 0
            if mentionsUnit(module, in: name) { score += 4 }
            if course { score += 3 }
            if isPastPapers(name) { score += 2 }
            if mentions(#"\b"# + module.level.lowercased() + #"\b"#, in: path) { score += 1 }
            if best.map({ score > $0.score }) ?? true { best = (subject.id, score) }
        }
        return best?.id
    }

    /// A divider of yours for the paper's course ("Chemistry", "Chem"), to make its subject in.
    static func courseDivider(for module: Module, among dividers: [(id: UUID, name: String)]) -> UUID? {
        dividers.first { divider in
            let name = normalized(divider.name)
            return mentionsCourse(module, in: name) && !mentionsOtherCourse(module, in: name)
        }?.id
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: #"[_\-./,:()]+"#, with: " ", options: .regularExpression)
    }

    private static func mentions(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isPastPapers(_ text: String) -> Bool {
        mentions(#"\bpps?\b|past ?papers?|\bpapers\b"#, in: text)
    }

    private static func mentionsUnit(_ module: Module, in text: String) -> Bool {
        if mentions(#"\b"# + module.code.lowercased() + #"\b"#, in: text) { return true }
        let unit = module.unit
        guard let number = unit.last.flatMap({ Int(String($0)) }) else { return false }
        let words: String
        switch unit.dropLast() {
        case "U": words = "u|unit"
        case "P": words = "p|pure|pure maths|pure mathematics"
        case "FP": words = "fp|further pure"
        case "M": words = "m|mech|mechanics"
        case "S": words = "s|stat|stats|statistics"
        case "D": words = "d|decision"
        case "C1", "C3": return mentions(#"\bc ?"# + unit.dropFirst() + #"\b|\bcore ?"# + unit.dropFirst() + #"\b"#, in: text)
        default: return false
        }
        return mentions(#"\b("# + words + #") ?"# + String(number) + #"\b"#, in: text)
    }

    private static let coursePatterns: [String: String] = [
        "Chemistry": #"chem"#,
        "Physics": #"phys"#,
        "Biology": #"\bbio"#,
        "Maths": #"math"#,
        "Further Maths": #"further|\bfm\b"#
    ]

    private static func mentionsCourse(_ module: Module, in text: String) -> Bool {
        coursePatterns[module.course].map { mentions($0, in: text) } ?? false
    }

    /// The name belongs to another course (maths units may sit under Maths or Further Maths).
    private static func mentionsOtherCourse(_ module: Module, in text: String) -> Bool {
        let maths = ["Maths", "Further Maths"]
        return coursePatterns.contains { course, pattern in
            course != module.course && !(maths.contains(course) && maths.contains(module.course)) && mentions(pattern, in: text)
        }
    }
}

/// The marks on each page of an exam paper, for speedruns. Pearson Edexcel prints each part's
/// marks at the end of its last line, "(2)", and "(Total for Question 3 = 7 marks)" after each
/// question; multiple-choice questions have only the total. Cambridge and OCR print "[2]".
/// Checked against real IAL papers (physics, chemistry, biology, maths): every one adds up to
/// the total the paper prints on its front.
enum PaperMarks {
    struct Count {
        var perPage: [Int]
        /// "The total mark for this paper is 75", when the paper says.
        var paperTotal: Int?
    }

    private enum Event {
        case part(Int)
        case total(Int)
    }

    /// Question by question: a question's part marks go on the pages they're printed on; when
    /// there are none (multiple choice) or they come to less than the question's total, the
    /// rest goes on the page with the total. Part marks with no total after them still count.
    static func count(pages texts: [String]) -> Count {
        var perPage = [Int](repeating: 0, count: texts.count)
        var pending: [(page: Int, marks: Int)] = []
        for (page, text) in texts.enumerated() {
            for event in events(in: text) {
                switch event {
                case .part(let marks):
                    pending.append((page, marks))
                case .total(let total):
                    settle(pending, total: total, page: page, into: &perPage)
                    pending = []
                }
            }
        }
        for item in pending { perPage[item.page] += item.marks }
        return Count(perPage: perPage, paperTotal: texts.lazy.compactMap(paperTotal).first)
    }

    private static func settle(_ parts: [(page: Int, marks: Int)], total: Int, page: Int, into perPage: inout [Int]) {
        let found = parts.reduce(0) { $0 + $1.marks }
        if found <= total {
            for part in parts { perPage[part.page] += part.marks }
            perPage[page] += total - found
            return
        }
        // More than the question is worth (something else looked like a mark): its total,
        // shared out over the same pages.
        var given = 0
        for (index, part) in parts.enumerated() {
            let share = index == parts.count - 1 ? total - given : Int((Double(total * part.marks) / Double(found)).rounded())
            given += share
            perPage[part.page] += share
        }
    }

    private static let totalPattern = try? NSRegularExpression(
        pattern: #"\(\s*Total\s+for\s+Question\s+\S+\s*(?:=|is)\s*(\d{1,3})\s*marks?\s*\)"#, options: [.caseInsensitive])
    /// "(2)" or "[2]" ending a line, not "f(2)".
    private static let partPattern = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])[(\[](\d{1,2})[)\]][ \t]*$"#, options: [.anchorsMatchLines])

    /// The marks on a page, in the order they're printed.
    private static func events(in text: String) -> [Event] {
        let string = text as NSString
        let whole = NSRange(location: 0, length: string.length)
        var found: [(location: Int, event: Event)] = []
        var totals: [NSRange] = []
        for match in totalPattern?.matches(in: text, range: whole) ?? [] {
            guard let value = Int(string.substring(with: match.range(at: 1))), value <= 60 else { continue }
            totals.append(match.range)
            found.append((match.range.location, .total(value)))
        }
        for match in partPattern?.matches(in: text, range: whole) ?? [] {
            guard !totals.contains(where: { NSLocationInRange(match.range.location, $0) }),
                  !string.substring(with: string.lineRange(for: match.range)).localizedCaseInsensitiveContains("total"),
                  let value = Int(string.substring(with: match.range(at: 1))), value > 0, value <= 30 else { continue }
            found.append((match.range.location, .part(value)))
        }
        return found.sorted { $0.location < $1.location }.map { $0.event }
    }

    static func paperTotal(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"total marks? for this paper (?:is|=) (\d{1,3})"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }
}
