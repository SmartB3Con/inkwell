import Foundation

/// Validates source evidence independently of model output. A failed check means
/// the report cannot be presented as evidence, even if a model says it matches.
enum ExaminerReportEvidence {
    struct Identity {
        let code: String
        let year: Int
        let session: String
    }

    static func validate(url: URL, reportText: String, identity: Identity,
                         question: String, excerpt: String) -> Bool {
        guard matchesIdentity(url: url, reportText: reportText, identity: identity) else { return false }
        let quote = normalize(excerpt)
        let full = normalize(reportText)
        guard quote.count >= 30, quote.count <= 800, full.contains(quote) else { return false }
        let number = normalize(question).replacingOccurrences(of: "question ", with: "")
        guard !number.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: number)
        let pattern = #"(?:\bquestion\s*|^)"# + escaped + #"(?![a-z0-9])"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              expression.firstMatch(in: quote, range: NSRange(quote.startIndex..., in: quote)) != nil else { return false }
        guard quote.contains("difficult") || quote.contains("challenging") || quote.contains("hardest") else { return false }
        return true
    }

    static func matchesIdentity(url: URL, reportText: String, identity: Identity) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "qualifications.pearson.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.path.lowercased().hasSuffix(".pdf"),
              (2000...2100).contains(identity.year),
              !identity.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !identity.session.isEmpty else { return false }
        let header = normalize(String(reportText.prefix(16_000)))
        let code = normalize(identity.code).replacingOccurrences(of: " ", with: "")
        let compactHeader = header.replacingOccurrences(of: " ", with: "")
        guard compactHeader.contains(code), header.contains(String(identity.year)),
              header.contains("examiner") || header.contains("principal examiner feedback") else { return false }
        let session = normalize(identity.session)
        let months: [String]
        switch session {
        case "jan", "january": months = ["january", "jan"]
        case "may", "jun", "june", "may june": months = ["may", "june"]
        case "oct", "october", "nov", "november", "october november": months = ["october", "november"]
        default: return false
        }
        guard months.contains(where: { header.split(separator: " ").contains(Substring($0)) }) else { return false }
        return true
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}
