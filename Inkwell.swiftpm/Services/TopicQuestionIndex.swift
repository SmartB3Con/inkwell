import SwiftUI
import PDFKit
import Vision
import CryptoKit

extension Notification.Name {
    static let topicIndexDidChange = Notification.Name("Inkwell.topicIndexDidChange")
}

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

    func index(note: NoteMeta, url: URL, catalog: ModuleTopicCatalog?, useCodex: Bool,
               progress: ((String) -> Void)? = nil) async throws -> PaperTopicIndex {
        let savedURL = url.deletingLastPathComponent().appendingPathComponent("topics.json")
        var previous = papers[note.id]
        if previous == nil, FileManager.default.fileExists(atPath: savedURL.path) {
            guard let data = try? Data(contentsOf: savedURL),
                  let saved = try? JSONDecoder().decode(PaperTopicIndex.self, from: data) else {
                throw TopicIndexFailure.server("Couldn't read this paper's saved question tags. The index was kept for recovery instead of being replaced.")
            }
            previous = saved
        }
        let savedIndex = previous
        let worker = Task.detached(priority: .userInitiated) { () throws -> PaperTopicIndex in
            guard let doc = TopicalQuestions.sourceDocument(at: url), !doc.isLocked else { throw TopicalQuestions.Failure.missingPaper(note.title) }
            let stamp = Self.fingerprint(url)
            let header = (0..<min(2, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            let found = PastPaperSorter.module(in: header)
                ?? PastPaperSorter.module(in: note.title)
                ?? note.origin.flatMap { PastPaperSorter.module(in: $0.fileName) }
            var module: ModuleTopicCatalog
            if let catalog = catalog, let found = found, found.code != catalog.code {
                throw TopicIndexFailure.server("This paper appears to be \(found.code), but this module is set to \(catalog.code).")
            }
            if let catalog = catalog, found == nil || found?.code == catalog.code {
                module = catalog.topics.isEmpty ? (SpecificationTopics.catalog(code: catalog.code) ?? catalog) : catalog
            }
            else if let found = found { module = .initial(code: found.code, name: "\(found.course) \(found.unit)") }
            else { throw TopicIndexFailure.server("Choose the module for \(note.title) in Module & Topics, then index it again.") }
            // Recover appended topics from a partially saved paper after an app restart.
            if let saved = savedIndex?.catalog, saved.code == module.code,
               saved.syllabusURL == module.syllabusURL, saved.topics.count > module.topics.count,
               zip(module.topics, saved.topics).allSatisfy({ $0.0.id == $0.1.id && $0.0.name == $0.1.name }) {
                module = saved
            }
            var questions: [TopicalQuestion]
            if let previous = savedIndex, !previous.questions.isEmpty, previous.fingerprint == stamp, previous.catalog.code == module.code {
                questions = previous.questions
            } else {
                questions = TopicalQuestions.detect(in: doc, note: note)
                if let previous = savedIndex, previous.catalog.code == module.code {
                    for index in questions.indices {
                        guard let old = previous.questions.first(where: { $0.id == questions[index].id }), old.topicsReviewed else { continue }
                        questions[index].topicIDs = old.topicIDs
                        questions[index].topicsReviewed = true
                        questions[index].topicSource = old.topicSource
                    }
                    if previous.pageCount == doc.pageCount {
                        let detectedIDs = Set(questions.map(\.id))
                        questions.append(contentsOf: previous.questions.filter { question in
                            !question.id.hasPrefix("\(note.id)-q") && !detectedIDs.contains(question.id)
                                && !question.portions.isEmpty && question.portions.allSatisfy {
                                    $0.page >= 0 && $0.page < doc.pageCount && $0.top >= 0 && $0.bottom <= 1 && $0.top < $0.bottom
                                }
                        }.map { question in
                            var copy = question
                            copy.examinerEvidence = nil
                            return copy
                        })
                    }
                }
            }
            let previousByID = Dictionary((savedIndex?.questions ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let samePDF = savedIndex?.fingerprint == stamp
            for index in questions.indices {
                try Task.checkCancellation()
                let old = previousByID[questions[index].id]
                if !samePDF || questions[index].text.isEmpty {
                    questions[index].text = Self.text(questions[index], in: doc)
                }
                if !samePDF || questions[index].contentSignature == nil {
                    questions[index].contentSignature = Self.signature(questions[index], document: doc)
                }
                if !samePDF, let old, old.classificationSignature != questions[index].contentSignature {
                    questions[index].classificationSignature = nil
                    questions[index].difficulty = nil
                    questions[index].examinerEvidence = nil
                    if !questions[index].topicsReviewed {
                        questions[index].topicIDs = []
                        questions[index].topicSource = "Unclassified"
                    }
                }
                if let old, let signature = questions[index].contentSignature,
                   old.classificationSignature == signature {
                    questions[index].classificationSignature = signature
                    questions[index].topicIDs = old.topicIDs
                    questions[index].topicSource = old.topicSource
                    questions[index].difficulty = old.difficulty
                    questions[index].topicsReviewed = old.topicsReviewed
                    if samePDF { questions[index].examinerEvidence = old.examinerEvidence }
                }
                if !questions[index].topicsReviewed && !questions[index].topicSource.hasPrefix("Codex") {
                    questions[index].topicIDs = module.suggestions(for: questions[index].text)
                    questions[index].topicSource = questions[index].topicIDs.isEmpty ? "Unclassified" : "Local suggestion · needs review"
                }
            }
            return PaperTopicIndex(fingerprint: stamp, catalog: module, questions: questions, pageCount: doc.pageCount)
        }
        var result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        // Persist detection before starting Codex so completed batches survive cancellation.
        try save(result, noteID: note.id, url: url)
        if useCodex && !result.questions.isEmpty {
            let pending = result.questions.filter {
                !$0.hasCurrentClassification
            }.map { $0.id }
            guard !pending.isEmpty else { return result }
            let specification = try await SpecificationTopics.excerpt(for: result.catalog)
            var report: ExaminerReportLookup.Verified?
            if TopicServerSettings.connection == .native,
               let identity = await ExaminerReportLookup.identity(code: result.catalog.code, paper: url, title: note.title) {
                report = await ExaminerReportLookup.find(identity)
            }
            try Task.checkCancellation()
            let batchSize = 8
            for offset in stride(from: 0, to: pending.count, by: batchSize) {
                try Task.checkCancellation()
                let ids = Set(pending[offset..<min(offset + batchSize, pending.count)])
                let batch = result.questions.filter { ids.contains($0.id) }
                progress?("Classifying questions \(offset + 1)-\(min(offset + batchSize, pending.count)) of \(pending.count)")
                let pictures: [TopicClassifierRequest.Picture]
                if batch.contains(where: { $0.requiresVisualContext }) {
                    let imageWorker = Task.detached(priority: .utility) { Self.pictures(batch, url: url) }
                    pictures = await withTaskCancellationHandler(operation: { await imageWorker.value }, onCancel: { imageWorker.cancel() })
                } else { pictures = [] }
                try Task.checkCancellation()
                var input = TopicClassifierRequest(catalog: result.catalog, paperTitle: note.title,
                    questions: batch.map { .init(id: $0.id, label: $0.label, text: String($0.text.prefix(12_000))) }, pictures: pictures)
                input.specificationExcerpt = specification
                if let report { input.examinerReport = .init(sourceURL: report.url.absoluteString, pages: report.pages) }
                let classified = try await TopicClassifier.classify(input)
                var response = try classified.preservingCatalog(result.catalog)
                if result.catalog.topics.isEmpty {
                    for index in response.assignments.indices { response.assignments[index].needsReview = true }
                }
                let rated = try response.applying(to: batch, moduleCode: result.catalog.code)
                // Keep crop edits made while Codex was working.
                if let latest = papers[note.id], latest.fingerprint == result.fingerprint { result = latest }
                let sentSignatures = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0.contentSignature) })
                let byID = Dictionary(uniqueKeysWithValues: rated.map { ($0.id, $0) })
                let assignments = Dictionary(uniqueKeysWithValues: response.assignments.map { ($0.id, $0) })
                let pictureCounts = Dictionary(grouping: pictures, by: { $0.questionID }).mapValues { $0.count }
                for index in result.questions.indices where ids.contains(result.questions[index].id) {
                    let id = result.questions[index].id
                    guard let currentSignature = sentSignatures[id],
                          currentSignature == result.questions[index].contentSignature,
                          var question = byID[id] else { continue }
                    // If a necessary diagram could not fit the upload budget, retry it next time.
                    if question.requiresVisualContext && (pictureCounts[id] ?? 0) < question.portions.count {
                        question.topicSource = "Codex · diagram review needed"
                        question.classificationSignature = nil
                    } else {
                        question.classificationSignature = question.contentSignature
                    }
                    if let report, let excerpt = assignments[id]?.examinerExcerpt, !excerpt.isEmpty {
                        let fullText = report.pages.joined(separator: "\n")
                        if ExaminerReportEvidence.validate(url: report.url, reportText: fullText,
                            identity: report.identity, question: question.label, excerpt: excerpt),
                           let page = report.pages.firstIndex(where: { $0.localizedCaseInsensitiveContains(excerpt) }) {
                            question.examinerEvidence = ExaminerFinding(url: report.url.absoluteString, excerpt: excerpt, reportPage: page + 1)
                        }
                    }
                    result.questions[index] = question
                }
                result.catalog = response.catalog
                try Task.checkCancellation()
                try save(result, noteID: note.id, url: url)
            }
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
        updated.contentSignature = nil
        updated.classificationSignature = nil
        updated.difficulty = nil
        updated.examinerEvidence = nil
        if let index = result.questions.firstIndex(where: { $0.id == question.id }) { result.questions[index] = updated }
        else { result.questions.append(updated) }
        try save(result, noteID: question.noteID, url: url)
    }

    private func save(_ index: PaperTopicIndex, noteID: UUID, url: URL) throws {
        let data = try JSONEncoder().encode(index)
        try data.write(to: url.deletingLastPathComponent().appendingPathComponent("topics.json"), options: .atomic)
        revision += 1
        papers[noteID] = index
        NotificationCenter.default.post(name: .topicIndexDidChange, object: noteID)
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

    nonisolated private static func picture(_ portion: QuestionPortion, in document: PDFDocument,
                                           size limit: CGSize = CGSize(width: 850, height: 1200)) -> UIImage? {
        guard portion.top >= 0, portion.bottom <= 1, portion.bottom > portion.top,
              let page = document.page(at: portion.page) else { return nil }
        let image = page.thumbnail(of: limit, for: .cropBox)
        let size = CGSize(width: image.size.width, height: max(1, image.size.height * (portion.bottom - portion.top)))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.white.setFill(); UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(at: CGPoint(x: 0, y: -image.size.height * portion.top))
        }
    }

    nonisolated private static func signature(_ question: TopicalQuestion, document: PDFDocument) -> String? {
        struct Content: Encodable {
            let version: Int
            let text: String
            let portions: [QuestionPortion]
            let images: [String]
        }
        var images: [String] = []
        // Hash every crop at low resolution so changed diagrams invalidate a
        // rating even when the question text does not explicitly mention a figure.
        for portion in question.portions {
            if Task.isCancelled { return nil }
            guard let image = picture(portion, in: document, size: CGSize(width: 240, height: 340)),
                  let data = image.jpegData(compressionQuality: 0.3) else { return nil }
            images.append(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Content(version: 1, text: question.text,
            portions: question.portions, images: images)) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func pictures(_ questions: [TopicalQuestion], url: URL) -> [TopicClassifierRequest.Picture] {
        guard let doc = TopicalQuestions.sourceDocument(at: url) else { return [] }
        var result: [TopicClassifierRequest.Picture] = []
        var bytes = 0
        for question in questions where question.requiresVisualContext {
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
