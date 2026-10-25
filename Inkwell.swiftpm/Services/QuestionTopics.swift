import Foundation

struct QuestionTopic: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var keywords: [String]
    var scope: String? = nil
    var specificationReference: String? = nil
}

struct ModuleTopicCatalog: Codable, Equatable {
    var code: String
    var name: String
    var syllabusURL: String
    var topics: [QuestionTopic]
    var specification: String? = nil

    static let mechanics2 = ModuleTopicCatalog(
        code: "WME02", name: "Mechanics 2",
        syllabusURL: "https://qualifications.pearson.com/content/dam/pdf/International%20Advanced%20Level/Mathematics/2018/Specification-and-Sample-Assessment/international-a-level-maths-spec.pdf",
        topics: [
            QuestionTopic(id: "kinematics", name: "Kinematics", keywords: ["projectile", "projected", "trajectory", "position vector", "velocity vector", "acceleration vector", "displacement", "differentiate", "velocity is given", "acceleration is given"]),
            QuestionTopic(id: "centres-of-mass", name: "Centres of mass", keywords: ["centre of mass", "center of mass", "centre of gravity", "center of gravity", "lamina", "composite", "uniform wire", "framework"]),
            QuestionTopic(id: "work-energy", name: "Work and energy", keywords: ["kinetic energy", "potential energy", "work done", "power", "kilowatts", "engine", "driving force", "work-energy"]),
            QuestionTopic(id: "collisions", name: "Collisions", keywords: ["collides", "collision", "coefficient of restitution", "impulse", "momentum", "newton's law of restitution"]),
            QuestionTopic(id: "rigid-body-statics", name: "Statics of rigid bodies", keywords: ["equilibrium", "limiting equilibrium", "ladder", "hinge", "hinged", "pivot", "topple", "toppling", "suspended", "suspension", "moments about", "rough wall", "smooth wall"])
        ])

    static func initial(code: String, name: String) -> ModuleTopicCatalog {
        SpecificationTopics.catalog(code: code)
            ?? ModuleTopicCatalog(code: code.uppercased(), name: name, syllabusURL: "", topics: [])
    }

    /// Lightweight suggestions only. Ambiguous questions stay available for review/Codex.
    func suggestions(for text: String) -> [String] {
        let words = " " + text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        return topics.filter { topic in
            topic.keywords.contains { phrase in
                let normalized = phrase.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }.joined(separator: " ")
                return !normalized.isEmpty && words.contains(" " + normalized + " ")
            }
        }.map { $0.id }
    }

    func validated(allowEmptyTopics: Bool = false) throws -> ModuleTopicCatalog {
        guard !code.isEmpty, code.count <= 40, !name.isEmpty, name.count <= 160,
              (allowEmptyTopics || !topics.isEmpty), topics.count <= 100,
              Set(topics.map { $0.id }).count == topics.count,
              topics.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 80 && !$0.name.isEmpty && $0.name.count <= 160 && $0.keywords.count <= 40 }) else {
            throw TopicIndexFailure.invalidResponse
        }
        return self
    }
}

enum TopicIndexFailure: LocalizedError {
    case invalidResponse, missingServer, invalidServer, server(String)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "The classifier returned an incomplete or invalid topic index. Your saved tags were kept."
        case .missingServer: return "Add your classifier server in Classifier Settings first. Local topic suggestions and manual tags work without a server."
        case .invalidServer: return "Use HTTPS for a remote classifier, or http://localhost:8765 for a terminal on this iPad. Leave usernames and passwords out of the URL."
        case .server(let message): return message
        }
    }
}
