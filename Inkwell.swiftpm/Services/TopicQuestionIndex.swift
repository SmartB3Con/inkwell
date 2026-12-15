import SwiftUI
import PDFKit
import Vision

struct PaperTopicIndex: Codable {
    var fingerprint: String
    var catalog: ModuleTopicCatalog
    var questions: [TopicalQuestion]
    var pageCount: Int
}

@MainActor
final class TopicQuestionIndex: ObservableObject {
    @Published private(set) var papers: [UUID: PaperTopicIndex] = [:]
    private var revision = 0

    func load(notes: [NoteMeta], urls: [UUID: URL]) async {
        let version = revision
        let worker = Task.detached(priority: .utility) { () -> [UUID: PaperTopicIndex] in
            var result: [UUID: PaperTopicIndex] = [:]
            for note in notes {
                if Task.isCancelled { break }
                guard let url = urls[note.id], let data = try? Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("topics.json")),
                      let index = try? JSONDecoder().decode(PaperTopicIndex.self, from: data),
                      index.fingerprint == Self.fingerprint(url) else { continue }
                result[note.id] = index
            }
            return result
        }
        let loaded = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        if !Task.isCancelled, revision == version { papers = loaded }
    }

    nonisolated static func fingerprint(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? -1):\(values?.contentModificationDate?.timeIntervalSince1970 ?? -1)"
    }

    func index(note: NoteMeta, url: URL, catalog: ModuleTopicCatalog?, useCodex: Bool) async throws -> PaperTopicIndex {
        let previous = papers[note.id]
        let savedURL = url.deletingLastPathComponent().appendingPathComponent("topics.json")
        if previous == nil, FileManager.default.fileExists(atPath: savedURL.path),
           (try? JSONDecoder().decode(PaperTopicIndex.self, from: Data(contentsOf: savedURL))) == nil {
            throw TopicIndexFailure.server("Couldn't read this paper's saved question tags. The index was kept for recovery instead of being replaced.")
        }
        let worker = Task.detached(priority: .userInitiated) { () throws -> PaperTopicIndex in
            guard let doc = TopicalQuestions.sourceDocument(at: url), !doc.isLocked else { throw TopicalQuestions.Failure.missingPaper(note.title) }
            let stamp = Self.fingerprint(url)
            let header = (0..<min(2, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            let found = PastPaperSorter.module(in: header)
            let module: ModuleTopicCatalog
            if let catalog = catalog, found == nil || found?.code == catalog.code {
                module = catalog.topics.isEmpty ? (SpecificationTopics.catalog(code: catalog.code) ?? catalog) : catalog
            }
            else if let found = found { module = .initial(code: found.code, name: "\(found.course) \(found.unit)") }
            else { throw TopicIndexFailure.server("Choose the module for \(note.title) in Module & Topics, then index it again.") }
            var questions: [TopicalQuestion]
            if let previous = previous, previous.fingerprint == stamp, previous.catalog.code == module.code {
                questions = previous.questions
            } else { questions = TopicalQuestions.detect(in: doc, note: note) }
            for index in questions.indices {
                try Task.checkCancellation()
                if questions[index].text.isEmpty { questions[index].text = Self.text(questions[index], in: doc) }
                if !questions[index].topicsReviewed && questions[index].topicSource != "Codex" {
                    questions[index].topicIDs = module.suggestions(for: questions[index].text)
                    questions[index].topicSource = questions[index].topicIDs.isEmpty ? "Unclassified" : "Local suggestion Â· needs review"
                }
            }
            return PaperTopicIndex(fingerprint: stamp, catalog: module, questions: questions, pageCount: doc.pageCount)
        }
        var result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        if useCodex && !result.questions.isEmpty {
            let snapshot = result
            let imageWorker = Task.detached(priority: .userInitiated) { Self.pictures(snapshot.questions, url: url) }
            let pictures = await withTaskCancellationHandler(operation: { await imageWorker.value }, onCancel: { imageWorker.cancel() })
            try Task.checkCancellation()
            var input = TopicClassifierRequest(catalog: result.catalog, paperTitle: note.title,
                questions: result.questions.map { .init(id: $0.id, label: $0.label, text: String($0.text.prefix(12_000))) }, pictures: pictures)
            input.specificationExcerpt = try await SpecificationTopics.excerpt(for: result.catalog)
            var report: ExaminerReportLookup.Verified?
            if TopicServerSettings.connection == .native,
               let identity = await ExaminerReportLookup.identity(code: result.catalog.code, paper: url, title: note.title) {
                report = await ExaminerReportLookup.find(identity)
            }
            try Task.checkCancellation()
            if let report { input.examinerReport = .init(sourceURL: report.url.absoluteString, pages: report.pages) }
            var response = try await TopicClassifier.classify(input)
            if result.catalog.topics.isEmpty {
                for index in response.assignments.indices { response.assignments[index].needsReview = true }
            }
            result.questions = try response.applying(to: result.questions, moduleCode: result.catalog.code)
            if let report {
                for assignment in response.assignments {
                    guard let excerpt = assignment.examinerExcerpt, !excerpt.isEmpty,
                          let index = result.questions.firstIndex(where: { $0.id == assignment.id }) else { continue }
                    let question = result.questions[index]
                    for (page, text) in report.pages.enumerated() {
                        if ExaminerReportEvidence.validate(url: report.url, reportText: report.pages.joined(separator: "\n"),
                            identity: report.identity, question: question.label, excerpt: excerpt),
                            text.localizedCaseInsensitiveContains(excerpt) {
                            result.questions[index].examinerEvidence = ExaminerFinding(url: report.url.absoluteString, excerpt: excerpt, reportPage: page + 1)
                            break
                        }
                    }
                }
            }
            // Stable IDs from the supplied catalog are required so corrections stay meaningful.
            if !result.catalog.topics.isEmpty && (result.catalog.topics.map({ $0.id + "|" + $0.name }) != response.catalog.topics.map({ $0.id + "|" + $0.name }) || result.catalog.syllabusURL != response.catalog.syllabusURL) {
                throw TopicIndexFailure.invalidResponse
            }
            // Keep supplied scope/provenance. The model returns tags, not a replacement syllabus.
            if result.catalog.topics.isEmpty { result.catalog = response.catalog }
        }
        try Task.checkCancellation()
        try save(result, noteID: note.id, url: url)
        return result
    }

    func update(_ question: TopicalQuestion, catalog: ModuleTopicCatalog, url: URL) async throws {
        let details = try await Task.detached(priority: .userInitiated) { () throws -> (String, Int) in
            guard let doc = TopicalQuestions.sourceDocument(at: url) else { throw TopicalQuestions.Failure.missingPaper(question.paperTitle) }
            return (Self.text(question, in: doc), doc.pageCount)
        }.value
        var result = papers[question.noteID] ?? PaperTopicIndex(fingerprint: Self.fingerprint(url), catalog: catalog, questions: [], pageCount: details.1)
        var updated = question
        updated.text = details.0
        if let index = result.questions.firstIndex(where: { $0.id == question.id }) { result.questions[index] = updated }
        else { result.questions.append(updated) }
        try save(result, noteID: question.noteID, url: url)
    }

    private func save(_ index: PaperTopicIndex, noteID: UUID, url: URL) throws {
        let data = try JSONEncoder().encode(index)
        try data.write(to: url.deletingLastPathComponent().appendingPathComponent("topics.json"), options: .atomic)
        revision += 1
        papers[noteID] = index
    }

    nonisolated private static func text(_ question: TopicalQuestion, in document: PDFDocument) -> String {
        question.portions.compactMap { portion -> String? in
            autoreleasepool {
                guard let page = document.page(at: portion.page) else { return nil }
                let bounds = page.bounds(for: .cropBox)
                if page.rotation % 360 == 0 {
                    let rect = CGRect(x: bounds.minX, y: bounds.maxY - bounds.height * portion.bottom,
                                      width: bounds.width, height: bounds.height * (portion.bottom - portion.top))
                    if let text = page.selection(for: rect)?.string, text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 { return text }
                }
                guard let image = picture(portion, in: document)?.cgImage else { return nil }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.preferBackgroundProcessing = true
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    nonisolated private static func picture(_ portion: QuestionPortion, in document: PDFDocument) -> UIImage? {
        guard portion.top >= 0, portion.bottom <= 1, portion.bottom > portion.top,
              let page = document.page(at: portion.page) else { return nil }
        let image = page.thumbnail(of: CGSize(width: 850, height: 1200), for: .cropBox)
        let size = CGSize(width: image.size.width, height: max(1, image.size.height * (portion.bottom - portion.top)))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(at: CGPoint(x: 0, y: -image.size.height * portion.top))
        }
    }

    nonisolated private static func pictures(_ questions: [TopicalQuestion], url: URL) -> [TopicClassifierRequest.Picture] {
        guard let doc = TopicalQuestions.sourceDocument(at: url) else { return [] }
        var result: [TopicClassifierRequest.Picture] = []
        var bytes = 0
        for question in questions {
            for portion in question.portions {
                if Task.isCancelled { return [] }
                if bytes >= 5_000_000 || result.count >= 40 { return result }
                let data: Data? = autoreleasepool { picture(portion, in: doc)?.jpegData(compressionQuality: 0.55) }
                guard let data = data, bytes + data.count <= 5_000_000, result.count < 40 else { continue }
                bytes += data.count
                result.append(.init(questionID: question.id, page: portion.page + 1, jpeg: data.base64EncodedString()))
            }
        }
        return result
    }
}
