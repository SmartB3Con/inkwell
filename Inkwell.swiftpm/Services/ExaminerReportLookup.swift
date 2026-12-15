import Foundation
import PDFKit

/// Ask the selected Codex model to find a report, then independently read and
/// verify the PDF. A search result or model-provided quotation is never evidence.
enum ExaminerReportLookup {
    struct Verified {
        let identity: ExaminerReportEvidence.Identity
        let url: URL
        let pages: [String]
    }

    static func identity(code: String, paper: URL, title: String) async -> ExaminerReportEvidence.Identity? {
        await Task.detached(priority: .utility) { () -> ExaminerReportEvidence.Identity? in
            let document = TopicalQuestions.sourceDocument(at: paper)
            let header = (0..<min(document?.pageCount ?? 0, 3)).compactMap { document?.page(at: $0)?.string }.joined(separator: " ") + " " + title
            let expression = try? NSRegularExpression(pattern: #"(?i)\b(january|jan|may|june|jun|october|oct|november|nov)\s*[-/]?\s*(20\d{2})\b"#)
            let range = NSRange(header.startIndex..., in: header)
            guard let match = expression?.firstMatch(in: header, range: range),
                  let month = Range(match.range(at: 1), in: header), let yearRange = Range(match.range(at: 2), in: header),
                  let year = Int(header[yearRange]) else { return nil }
            return ExaminerReportEvidence.Identity(code: code, year: year, session: String(header[month]))
        }.value
    }

    @MainActor static func find(_ identity: ExaminerReportEvidence.Identity) async -> Verified? {
        let prompt = """
        Search the web for the official Pearson Edexcel International A Level examiner report PDF
        for paper \(identity.code), \(identity.session) \(identity.year). Return only the direct
        https://qualifications.pearson.com PDF URL. Check the paper code and session. If no exact
        report can be found, return NOT FOUND. Do not invent URLs.
        """
        do {
            let answer = try await NativeCodexClient.shared.chat(prompt: prompt, images: [], history: [], searchWeb: true)
            try Task.checkCancellation()
            let regex = try NSRegularExpression(pattern: #"https://qualifications\.pearson\.com/[^\s<>\"\)\]]+\.pdf"#, options: [.caseInsensitive])
            guard let match = regex.firstMatch(in: answer, range: NSRange(answer.startIndex..., in: answer)),
                  let range = Range(match.range, in: answer), let url = URL(string: String(answer[range])) else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let (temporary, response) = try await URLSession.shared.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.host?.lowercased() == "qualifications.pearson.com",
                  let size = try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= 20_000_000 else { return nil }
            return await Task.detached(priority: .utility) { () -> Verified? in
                guard let document = PDFDocument(url: temporary), !document.isLocked,
                      (1...80).contains(document.pageCount) else { return nil }
                let pages = (0..<document.pageCount).map { String((document.page(at: $0)?.string ?? "").prefix(20_000)) }
                let text = pages.joined(separator: "\n")
                guard text.count < 150_000,
                      ExaminerReportEvidence.matchesIdentity(url: url, reportText: text, identity: identity) else { return nil }
                return Verified(identity: identity, url: url, pages: pages)
            }.value
        } catch { return nil }
    }
}
