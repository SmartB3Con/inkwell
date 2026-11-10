import Foundation
import Combine
import Security

struct PCSharedLink: Codable, Identifiable {
    var id: String
    var url: String
    var createdAt: String

    var destination: URL? {
        guard let value = URL(string: url), ["http", "https"].contains(value.scheme?.lowercased() ?? ""),
              value.host != nil, value.user == nil, value.password == nil else { return nil }
        return value
    }
}

private final class PCNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// A paired, local-Wi-Fi connection. No background listener or internet relay on the iPad.
@MainActor
final class PCBridge: ObservableObject {
    static let shared = PCBridge()
    @Published private(set) var address = UserDefaults.standard.string(forKey: "Inkwell.pcAddress") ?? ""
    @Published private(set) var links: [PCSharedLink] = []
    @Published private(set) var isPairing = false
    @Published private(set) var isSending = false
    @Published private(set) var isRefreshing = false
    @Published var message: String?
    @Published var failure: String?
    var isPaired: Bool { !address.isEmpty && !token.isEmpty }

    private let session: URLSession
    private let redirect: PCNoRedirect
    private var generation = 0
    private var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PCLinks.json")
    }
    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.inkwellnotes.pc", kSecAttrAccount as String: "paired-pc"]
    }
    private var token: String {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 180
        let redirect = PCNoRedirect()
        self.redirect = redirect
        session = URLSession(configuration: configuration, delegate: redirect, delegateQueue: nil)
        if let url = cacheURL, let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode([PCSharedLink].self, from: data) {
            links = cached.filter { $0.destination != nil && UUID(uuidString: $0.id) != nil }
        }
    }

    nonisolated static func validatedAddress(_ input: String) throws -> URL {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.contains("://") { raw = "http://" + raw }
        guard let url = URL(string: raw), url.scheme == "http", let host = url.host,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw PCFailure("Enter the PC address shown in Inkwell on PC, such as http://192.168.1.185:8766.") }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = pieces.compactMap { UInt8($0) }
        guard pieces.count == 4, bytes.count == 4,
              zip(pieces, bytes).allSatisfy({ String($0.1) == String($0.0) }),
              bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168),
              (1...65535).contains(url.port ?? 80) else { throw PCFailure("Use the PC’s local Wi-Fi IPv4 address. Internet addresses are not supported.") }
        return url
    }

    func pair(address input: String, code: String) async -> Bool {
        guard !isPairing else { return false }
        isPairing = true; failure = nil; message = nil
        defer { isPairing = false }
        do {
            let base = try Self.validatedAddress(input)
            var request = URLRequest(url: base.appendingPathComponent("v1/pair"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()])
            let (data, response) = try await session.data(for: request)
            try Self.check(response, data: data)
            guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let credential = value["token"] as? String, credential.count == 64 else { throw PCFailure("The PC returned an invalid pairing response.") }
            var query = keychainQuery
            let secret = Data(credential.utf8)
            let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: secret] as CFDictionary)
            if status == errSecItemNotFound {
                query[kSecValueData as String] = secret
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw PCFailure("Couldn't save the PC connection securely.") }
            } else if status != errSecSuccess { throw PCFailure("Couldn't update the PC connection.") }
            generation += 1
            address = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            UserDefaults.standard.set(address, forKey: "Inkwell.pcAddress")
            links = []; try? saveLinks()
            message = "Connected to your PC."
            await refreshLinks()
            return true
        } catch { failure = Self.describe(error); return false }
    }

    func disconnect() {
        generation += 1
        SecItemDelete(keychainQuery as CFDictionary)
        address = ""; links = []; message = nil; failure = nil
        UserDefaults.standard.removeObject(forKey: "Inkwell.pcAddress")
        try? saveLinks()
    }

    func send(file: URL, noteID: UUID, title: String) async throws {
        guard !isSending else { throw PCFailure("A note is already being sent.") }
        isSending = true
        defer { isSending = false }
        let base = try Self.validatedAddress(address)
        let credential = token
        guard !credential.isEmpty else { throw PCFailure("Connect to your PC first.") }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 150_000_000 else { throw PCFailure("This note exceeds the 150 MB transfer limit.") }
        var request = URLRequest(url: base.appendingPathComponent("v1/notes/" + noteID.uuidString.lowercased()))
        request.httpMethod = "PUT"
        request.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        request.setValue(credential, forHTTPHeaderField: "X-Inkwell-Token")
        request.setValue(Data(String(title.prefix(200)).utf8).base64EncodedString(), forHTTPHeaderField: "X-Inkwell-Title")
        let (data, response) = try await session.upload(for: request, fromFile: file)
        try Self.check(response, data: data)
    }

    func refreshLinks() async {
        guard isPaired, !isRefreshing else { return }
        isRefreshing = true
        let version = generation
        defer { isRefreshing = false }
        do {
            let base = try Self.validatedAddress(address)
            var request = URLRequest(url: base.appendingPathComponent("v1/links"))
            request.setValue(token, forHTTPHeaderField: "X-Inkwell-Token")
            let (data, response) = try await session.data(for: request)
            try Self.check(response, data: data)
            guard data.count <= 2_000_000 else { throw PCFailure("The PC link list is too large.") }
            struct Envelope: Decodable { var links: [PCSharedLink] }
            let received = try JSONDecoder().decode(Envelope.self, from: data).links
            guard received.count <= 200, Set(received.map { $0.id }).count == received.count,
                  received.allSatisfy({ $0.destination != nil && UUID(uuidString: $0.id) != nil }) else { throw PCFailure("The PC sent an invalid link list.") }
            try Task.checkCancellation()
            guard generation == version else { return }
            links = received
            try saveLinks()
            failure = nil
        } catch is CancellationError {} catch {
            if generation == version { failure = Self.describe(error) }
        }
    }

    private func saveLinks() throws {
        guard let url = cacheURL else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(links).write(to: url, options: .atomic)
    }

    private static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw PCFailure(value?["error"] as? String ?? "Couldn't reach your PC. Open Inkwell on PC and keep both devices on the same Wi-Fi.")
        }
    }

    static func describe(_ error: Error) -> String {
        error is PCFailure ? error.localizedDescription : "Couldn't reach your PC. Open Inkwell on PC, allow Local Network access, and keep both devices on the same Wi-Fi."
    }
}

struct PCFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
