import UIKit
import PDFKit

struct ExaminerFinding: Codable, Equatable {
    var url: String
    var excerpt: String
    var reportPage: Int
}

/// Fractions measured down the displayed page, so scans and rotated PDFs can be cropped too.
struct QuestionPortion: Codable, Equatable {
    var page: Int
    var top: Double = 0
    var bottom: Double = 1
}

struct TopicalQuestion: Codable, Identifiable {
    var id: String
    var noteID: UUID
    var paperTitle: String
    var label: String
    var portions: [QuestionPortion]
    var text: String = ""
    var difficulty: String? = nil
    /// Content fingerprints allow Codex results to survive interrupted indexing.
    var contentSignature: String? = nil
    var classificationSignature: String? = nil
    /// Verified against the report PDF before being saved.
    var examinerEvidence: ExaminerFinding? = nil
    var topicIDs: [String] = []
    /// A person's corrections must survive rerunning automatic classification.
    var topicsReviewed: Bool = false
    var topicSource: String = "Unclassified"

    /// Visual cues and short OCR text warrant sending the cropped question image.
    var requiresVisualContext: Bool {
        let lower = text.lowercased()
        let cues = ["diagram", "figure", "fig.", "graph", "circuit", "shown", "illustrat",
                    "structure", "spectrum", "spectra", "apparatus", "table", "sketch",
                    "curve", "displayed", "below", "above", "labelled", "labeled"]
        return lower.trimmingCharacters(in: .whitespacesAndNewlines).count < 160
            || cues.contains(where: { lower.contains($0) })
    }

    var hasCurrentClassification: Bool {
        guard let contentSignature = contentSignature else { return false }
        return classificationSignature == contentSignature
    }

    func matchesAllTopics(_ required: Set<String>) -> Bool {
        required.isSubset(of: Set(topicIDs))
    }

    var pageLabel: String {
        guard let first = portions.first, let last = portions.last else { return "" }
        return first.page == last.page ? "Page \(first.page + 1)" : "Pages \(first.page + 1)–\(last.page + 1)"
    }
}

enum TopicalQuestions {
    /// Study tools use only the original paper. Re-create imported scan pages in
    /// memory, without including later photos, written solutions or other objects.
    static func sourceDocument(at url: URL) -> PDFDocument? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        let paths = NotePaths(dir: url.deletingLastPathComponent())
        guard url.lastPathComponent == paths.pdf.lastPathComponent,
              let data = try? Data(contentsOf: paths.meta),
              let note = try? NoteJSON.decoder.decode(NoteMeta.self, from: data),
              note.pages.count == document.pageCount else { return document }
        for (number, info) in note.pages.enumerated() {
            guard let id = info.sourcePhotoID,
                  note.objects.contains(where: { $0.id == id && $0.pageID == info.id && $0.kind == .image }),
                  let page = document.page(at: number) else { continue }
            let bounds = page.bounds(for: .cropBox)
            let scan: PDFPage? = autoreleasepool {
                guard let image = UIImage(contentsOfFile: paths.image(id).path) else { return nil }
                let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                    context.beginPage()
                    image.draw(in: ImagePlacement.fit(image.size, in: bounds))
                }
                return PDFDocument(data: pdf)?.page(at: 0)
            }
            guard let scan else { return nil }
            document.removePage(at: number)
            document.insert(scan, at: number)
        }
        return document
    }

    private struct Marker {
        var number: Int
        var page: Int
        var rect: CGRect
    }

    /// Edexcel prints a total after each whole question. Use it with the matching number
    /// in the left margin, rather than treating subparts, marks or page numbers as questions.
    /// Other layouts and image-only papers remain available through the manual crop picker.
    static func detect(in document: PDFDocument, note: NoteMeta) -> [TopicalQuestion] {
        let total = try! NSRegularExpression(pattern: #"(?i)Total\s+for\s+Question\s+(\d{1,2})\s*(?:=|is)\s*\d+\s*marks?\)?"#)
        let start = try! NSRegularExpression(pattern: #"(?im)^[\t ]*(?:Question[\t ]+)?(\d{1,2})(?=[\s.(]|$)"#)
        var starts: [Marker] = []
        var ends: [Marker] = []
        for index in 0..<document.pageCount {
            if Task.isCancelled { return [] }
            guard let page = document.page(at: index), page.rotation % 360 == 0 else { continue }
            let text = page.string ?? ""
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let bounds = page.bounds(for: .cropBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            for (regex, isEnd) in [(start, false), (total, true)] {
                for match in regex.matches(in: text, range: range) {
                    guard let numberRange = Range(match.range(at: 1), in: text),
                          let number = Int(text[numberRange]),
                          let selection = page.selection(for: isEnd ? match.range : match.range(at: 1)) else { continue }
                    let rect = selection.bounds(for: page)
                    guard !rect.isEmpty, bounds.intersects(rect) else { continue }
                    let marker = Marker(number: number, page: index, rect: rect)
                    if isEnd { ends.append(marker) }
                    else if rect.minX < bounds.minX + bounds.width * 0.25,
                            rect.midY > bounds.minY + bounds.height * 0.05,
                            rect.midY < bounds.maxY - bounds.height * 0.05 {
                        starts.append(marker)
                    }
                }
            }
        }
        func before(_ a: Marker, _ b: Marker) -> Bool {
            a.page < b.page || (a.page == b.page && a.rect.midY > b.rect.midY)
        }
        starts.sort(by: before)
        ends.sort(by: before)
        var previousEnd: Marker?
        var seen = Set<Int>()
        var questions: [TopicalQuestion] = []
        for end in ends {
            defer { previousEnd = end }
            guard !seen.contains(end.number), let beginning = starts.first(where: { candidate in
                candidate.number == end.number && before(candidate, end)
                    && (previousEnd.map { before($0, candidate) } ?? true)
            }) else { continue }
            questions.append(question(from: beginning, to: end, document: document, note: note))
            seen.insert(end.number)
        }
        return questions
    }

    private static func question(from start: Marker, to end: Marker, document: PDFDocument, note: NoteMeta) -> TopicalQuestion {
        let portions = (start.page...end.page).compactMap { index -> QuestionPortion? in
            guard let page = document.page(at: index) else { return nil }
            let bounds = page.bounds(for: .cropBox)
            let top = index == start.page ? max(0, Double((bounds.maxY - start.rect.maxY - 10) / bounds.height)) : 0
            let bottom = index == end.page ? min(1, Double((bounds.maxY - end.rect.minY + 18) / bounds.height)) : 1
            return QuestionPortion(page: index, top: top, bottom: bottom)
        }
        return TopicalQuestion(id: "\(note.id)-q\(end.number)", noteID: note.id, paperTitle: note.title,
                               label: "Question \(end.number)", portions: portions)
    }

    static func displaySize(_ page: PDFPage) -> CGSize {
        let size = page.bounds(for: .cropBox).size
        return abs(page.rotation) % 180 == 90 ? CGSize(width: size.height, height: size.width) : size
    }

    enum Failure: LocalizedError {
        case missingPaper(String), invalidSelection
        var errorDescription: String? {
            switch self {
            case .missingPaper(let title): return "Couldn't read \(title). Your selection has been kept; check that the paper is still available."
            case .invalidSelection: return "Choose at least one question with a valid page area."
            }
        }
    }

    /// Draw the original PDF only, leaving answers written in Inkwell out of the new worksheet.
    /// Each portion gets its own A4 page, preserving diagrams and the paper's answer space.
    static func pdf(questions: [TopicalQuestion], sources: [UUID: URL], title: String) throws -> Data {
        guard !questions.isEmpty else { throw Failure.invalidSelection }
        var documents: [UUID: PDFDocument] = [:]
        // Validate everything before starting: never silently produce a partial worksheet.
        for question in questions {
            if documents[question.noteID] == nil {
                guard let url = sources[question.noteID], let doc = TopicalQuestions.sourceDocument(at: url), !doc.isLocked else {
                    throw Failure.missingPaper(question.paperTitle)
                }
                documents[question.noteID] = doc
            }
            guard let doc = documents[question.noteID], !question.portions.isEmpty else { throw Failure.invalidSelection }
            for portion in question.portions {
                guard portion.page >= 0, portion.page < doc.pageCount,
                      let page = doc.page(at: portion.page), page.pageRef != nil,
                      portion.top.isFinite, portion.bottom.isFinite,
                      portion.top >= 0, portion.bottom <= 1, portion.bottom > portion.top,
                      displaySize(page).width > 0, displaySize(page).height > 0 else { throw Failure.invalidSelection }
            }
        }
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Inkwell"]
        return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { context in
            for (number, question) in questions.enumerated() {
                for portion in question.portions {
                    let page = documents[question.noteID]!.page(at: portion.page)!
                    let size = displaySize(page)
                    let cropHeight = size.height * CGFloat(portion.bottom - portion.top)
                    let scale = min(523 / size.width, 744 / cropHeight)
                    context.beginPage()
                    let header = "\(number + 1). \(question.label) · \(question.paperTitle) · p. \(portion.page + 1)"
                    (header as NSString).draw(in: CGRect(x: 36, y: 18, width: 523, height: 30), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: UIColor.darkGray
                    ])
                    let cg = context.cgContext
                    cg.saveGState()
                    cg.translateBy(x: 36, y: 54)
                    cg.scaleBy(x: scale, y: scale)
                    cg.clip(to: CGRect(x: 0, y: 0, width: size.width, height: cropHeight))
                    cg.translateBy(x: 0, y: -size.height * CGFloat(portion.top))
                    cg.translateBy(x: 0, y: size.height)
                    cg.scaleBy(x: 1, y: -1)
                    let ref = page.pageRef!
                    cg.concatenate(ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
                    cg.drawPDFPage(ref)
                    cg.restoreGState()
                }

            }
        }
    }
}
