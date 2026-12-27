import Foundation
import Security

enum TopicClassifierConnection: String, CaseIterable, Identifiable, Hashable {
    case native, bridge
    var id: String { rawValue }
    var label: String { self == .native ? "In Inkwell" : "Terminal bridge" }
}

enum TopicServerSettings {
    static var connection: TopicClassifierConnection {
        get { TopicClassifierConnection(rawValue: UserDefaults.standard.string(forKey: "topicClassifierConnection") ?? "") ?? .native }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "topicClassifierConnection") }
    }
    static var address: String {
        get { UserDefaults.standard.string(forKey: "topicClassifierAddress") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "topicClassifierAddress") }
    }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.inkwellnotes.topic-classifier",
         kSecAttrAccount as String: "server-access"]
    }
    static var token: String {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(address: String, token: String) throws {
        var item = query
        let data = Data(token.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw TopicIndexFailure.server("Couldn't save the server access token in Keychain.")
            }
        } else if status != errSecSuccess {
            throw TopicIndexFailure.server("Couldn't update the server access token in Keychain.")
        }
        self.address = address
    }
}

struct TopicClassification: Codable {
    struct Assignment: Codable {
        var id: String
        var topicIDs: [String]
        var needsReview: Bool
        var difficulty: String? = nil
        var examinerExcerpt: String? = nil
    }
    var catalog: ModuleTopicCatalog
    var assignments: [Assignment]

    /// Keep the original catalogue metadata and accept only appended concepts.
    func preservingCatalog(_ original: ModuleTopicCatalog) throws -> TopicClassification {
        guard catalog.code.uppercased() == original.code.uppercased() else { throw TopicIndexFailure.invalidResponse }
        if original.topics.isEmpty { return self }
        guard catalog.syllabusURL == original.syllabusURL, catalog.topics.count >= original.topics.count,
              zip(original.topics, catalog.topics).allSatisfy({ $0.0.id == $0.1.id && $0.0.name == $0.1.name }) else {
            throw TopicIndexFailure.invalidResponse
        }
        let additions = Array(catalog.topics.dropFirst(original.topics.count))
        func normalized(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let validID = try NSRegularExpression(pattern: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#)
        var names = Set(original.topics.map { normalized($0.name) })
        for topic in additions {
            guard validID.firstMatch(in: topic.id, range: NSRange(topic.id.startIndex..., in: topic.id)) != nil,
                  !normalized(topic.name).isEmpty, names.insert(normalized(topic.name)).inserted else {
                throw TopicIndexFailure.invalidResponse
            }
        }
        var result = self
        result.catalog = original
        result.catalog.topics += additions.map {
            var topic = $0
            topic.scope = "Codex suggestion based on the specification and paper"
            topic.specificationReference = nil
            return topic
        }
        _ = try result.catalog.validated()
        return result
    }

    func applying(to questions: [TopicalQuestion], moduleCode: String) throws -> [TopicalQuestion] {
        _ = try catalog.validated()
        let validTopics = Set(catalog.topics.map { $0.id })
        guard catalog.code.uppercased() == moduleCode.uppercased(),
              assignments.count == questions.count,
              Set(assignments.map { $0.id }) == Set(questions.map { $0.id }),
              Set(assignments.map { $0.id }).count == assignments.count,
              assignments.allSatisfy({ Set($0.topicIDs).isSubset(of: validTopics)
                  && Set($0.topicIDs).count == $0.topicIDs.count }) else { throw TopicIndexFailure.invalidResponse }
        let byID = Dictionary(uniqueKeysWithValues: assignments.map { ($0.id, $0) })
        return questions.map { question in
            guard let assignment = byID[question.id] else { return question }
            var updated = question
            if let level = assignment.difficulty?.lowercased(), ["easy", "medium", "hard"].contains(level) {
                updated.difficulty = level
            } else {
                updated.difficulty = nil
            }
            guard !question.topicsReviewed else { return updated }
            updated.topicIDs = assignment.topicIDs
            updated.topicSource = assignment.topicIDs.isEmpty ? "Unclassified" : "Codex"
            return updated
        }
    }
}

struct TopicClassifierRequest: Encodable {
    struct Question: Encodable { var id: String; var label: String; var text: String }
    struct Picture: Encodable { var questionID: String; var page: Int; var jpeg: String }
    var catalog: ModuleTopicCatalog
    var paperTitle: String
    var questions: [Question]
    var pictures: [Picture]
    struct SpecificationExcerpt: Encodable {
        var sourceURL: String
        var pdfPages: [Int]
        var text: String
    }
    var specificationExcerpt: SpecificationExcerpt? = nil
    struct ExaminerReport: Encodable {
        var sourceURL: String
        var pages: [String]
    }
    var examinerReport: ExaminerReport? = nil
}

final class TopicRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        let allowed = request.url?.scheme == original?.scheme && request.url?.host == original?.host && request.url?.port == original?.port
        completionHandler(allowed ? request : nil)
    }
}

enum TopicClassifier {
    static var isConfigured: Bool {
        TopicServerSettings.connection == .native ? NativeCodexClient.isAvailable : !TopicServerSettings.address.isEmpty
    }

    static func classify(_ input: TopicClassifierRequest) async throws -> TopicClassification {
        switch TopicServerSettings.connection {
        case .native: return try await NativeCodexClient.shared.classify(input)
        case .bridge: return try await classify(input, address: TopicServerSettings.address, token: TopicServerSettings.token)
        }
    }

    static func classify(_ input: TopicClassifierRequest, address: String, token: String) async throws -> TopicClassification {
        guard !address.isEmpty else { throw TopicIndexFailure.missingServer }
        guard let base = URL(string: address), (base.scheme == "https" || (base.scheme == "http" && base.host == "localhost")), base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil else { throw TopicIndexFailure.invalidServer }
        guard !token.isEmpty else { throw TopicIndexFailure.server("Enter your classifier server's access token. This is separate from your ChatGPT login.") }
        var request = URLRequest(url: base.appendingPathComponent("classify"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(input)
        guard request.httpBody!.count <= 10_000_000 else { throw TopicIndexFailure.server("This paper is too large for one classification request. Classify fewer questions at a time.") }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 240
        let session = URLSession(configuration: config, delegate: TopicRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw TopicIndexFailure.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_000_000 else { throw TopicIndexFailure.invalidResponse }
            data.append(byte)
        }
        guard http.statusCode == 200 else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: String])?["error"]
            throw TopicIndexFailure.server(message ?? "The classifier server returned HTTP \(http.statusCode). Your saved tags were kept.")
        }
        return try JSONDecoder().decode(TopicClassification.self, from: data)
    }
}
