import Foundation
import Combine
import UIKit

private let inkwellNativeCallback: @convention(c) (UnsafePointer<CChar>?) -> Void = { pointer in
    guard let pointer = pointer else { return }
    // Rust owns the string for this callback only; copy before crossing to the main actor.
    let text = String(cString: pointer)
    Task { @MainActor in NativeCodexClient.shared.receive(text) }
}

@MainActor
final class NativeCodexClient: ObservableObject {
    static let shared = NativeCodexClient()
    nonisolated static var isAvailable: Bool {
        #if INKWELL_NATIVE_CODEX
        return true
        #else
        return false
        #endif
    }

    @Published private(set) var isSignedIn = false
    @Published private(set) var isClassifying = false
    @Published private(set) var isConnecting = false
    @Published private(set) var accountName = ""
    @Published private(set) var signInURL: URL?
    @Published private(set) var failure: String?
    private var loginID: String?
    private var running = false
    private var stopping = false
    private var nativeExists = false
    private var starting: Task<Void, Error>?
    private var idleTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var activeClassification: UUID?
    private var activeThread: String?
    private var finalText = ""

    private struct Pending {
        var continuation: CheckedContinuation<Any, Error>
        var timeout: Task<Void, Never>
    }
    private var pending: [String: Pending] = [:]

    private init() {
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            }
    }

    func refreshAccount() async {
        guard Self.isAvailable, !isClassifying, !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false; scheduleIdleStop() }
        do {
            try await readAccount()
            failure = nil
        } catch is CancellationError {} catch {
            failure = error.localizedDescription
            stop()
        }
    }

    func signIn() async {
        guard !isClassifying, !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            failure = nil
            let result = try await request("account/login/start", params: ["type": "chatgpt"])
            guard let raw = result["authUrl"] as? String, let url = URL(string: raw), url.scheme == "https",
                  let host = url.host?.lowercased(), host == "openai.com" || host.hasSuffix(".openai.com")
                    || host == "chatgpt.com" || host.hasSuffix(".chatgpt.com"),
                  let id = result["loginId"] as? String else { throw TopicIndexFailure.invalidResponse }
            loginID = id
            signInURL = url
        } catch is CancellationError {} catch {
            failure = error.localizedDescription
            stop()
        }
    }

    func cancelSignIn() async {
        guard let id = loginID else { return }
        loginID = nil
        signInURL = nil
        _ = try? await request("account/login/cancel", params: ["loginId": id])
        scheduleIdleStop()
    }

    func signOut() async {
        guard !isClassifying, !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            _ = try await request("account/logout", params: [:])
            isSignedIn = false
            accountName = ""
            failure = nil
            stop()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func readAccount() async throws {
        let result = try await request("account/read", params: ["refreshToken": false])
        let account = result["account"] as? [String: Any]
        isSignedIn = account?["type"] as? String == "chatgpt"
        accountName = isSignedIn ? (account?["email"] as? String ?? "ChatGPT account") : ""
    }

    func classify(_ input: TopicClassifierRequest) async throws -> TopicClassification {
        guard !isClassifying else { throw TopicIndexFailure.server("Another paper is being classified. Wait for it to finish.") }
        let items = try NativeCodexProtocol.input(for: input)
        let operation = UUID()
        activeClassification = operation
        isClassifying = true
        failure = nil
        defer {
            activeClassification = nil
            activeThread = nil
            finalText = ""
            isClassifying = false
            scheduleIdleStop()
        }
        return try await withTaskCancellationHandler(operation: {
            do {
                try await readAccount()
                guard isSignedIn else { throw TopicIndexFailure.server("Sign in with ChatGPT in Classifier Settings first.") }
                let created = try await request("thread/start", params: ["ephemeral": true,
                    "approvalPolicy": "never", "sandbox": "read-only", "experimentalRawEvents": false])
                guard let thread = created["thread"] as? [String: Any], let id = thread["id"] as? String else {
                    throw TopicIndexFailure.invalidResponse
                }
                activeThread = id
                let turnKey = "turn:" + id
                let output = try await waitForResponse(id: turnKey, seconds: 240) {
                    Task { @MainActor in
                        do {
                            _ = try await self.request("turn/start", params: ["threadId": id, "input": items,
                                "effort": "low", "outputSchema": NativeCodexProtocol.outputSchema])
                        } catch { self.finish(turnKey, result: .failure(error)) }
                    }
                    return true
                }
                guard let text = output as? String else { throw TopicIndexFailure.invalidResponse }
                return try NativeCodexProtocol.decode(text, for: input)
            } catch {
                stop()
                throw error
            }
        }, onCancel: {
            Task { @MainActor in
                if self.activeClassification == operation { self.stop() }
            }
        })
    }

    private func ensureStarted() async throws {
        idleTask?.cancel()
        guard Self.isAvailable else { throw TopicIndexFailure.server("Codex is unavailable in this build of Inkwell.") }
        guard UIApplication.shared.applicationState != .background else { throw CancellationError() }
        if running { return }
        if let starting = starting { try await starting.value; return }
        guard !stopping else { throw TopicIndexFailure.server("Codex is still closing. Try again in a moment.") }
        let task = Task { @MainActor in
            let home = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("NativeCodex", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var protected = home
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protected.setResourceValues(values)
            _ = try await self.waitForResponse(id: "native-start", seconds: 30) {
                #if INKWELL_NATIVE_CODEX
                self.nativeExists = home.path.withCString { inkwell_codex_start($0, inkwellNativeCallback) }
                return self.nativeExists
                #else
                return false
                #endif
            }
        }
        starting = task
        defer { starting = nil }
        do { try await task.value } catch { stop(); throw error }
    }

    private func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        try await ensureStarted()
        let id = UUID().uuidString
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        guard data.count <= 10_000_000 else { throw TopicIndexFailure.server("This paper is too large. Classify fewer questions at a time.") }
        let text = String(decoding: data, as: UTF8.self)
        let value = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await self.waitForResponse(id: id, seconds: 45) {
                #if INKWELL_NATIVE_CODEX
                return text.withCString { inkwell_codex_request($0) }
                #else
                return false
                #endif
            }
        }, onCancel: {
            Task { @MainActor in self.finish(id, result: .failure(CancellationError())) }
        })
        guard let result = value as? [String: Any] else { throw TopicIndexFailure.invalidResponse }
        return result
    }

    private func waitForResponse(id: String, seconds: UInt64, send: () -> Bool) async throws -> Any {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any, Error>) in
            let timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
                self?.finish(id, result: .failure(TopicIndexFailure.server("Codex timed out. Your saved question tags were kept.")))
            }
            pending[id] = Pending(continuation: continuation, timeout: timeout)
            if !send() { finish(id, result: .failure(TopicIndexFailure.server("Codex couldn't accept the request. Try again."))) }
        }
    }

    private func finish(_ id: String, result: Result<Any, Error>) {
        guard let reply = pending.removeValue(forKey: id) else { return }
        reply.timeout.cancel()
        reply.continuation.resume(with: result)
    }

    fileprivate func receive(_ text: String) {
        guard text.utf8.count <= 2_000_000, let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if value["nativeReady"] as? Bool == true {
            guard nativeExists, !stopping else { return }
            running = true
            finish("native-start", result: .success([:]))
        } else if value["nativeStopped"] as? Bool == true {
            nativeExists = false
            running = false
            stopping = false
            failPending(CancellationError())
        } else if let message = value["nativeError"] as? String {
            failure = message
            failPending(TopicIndexFailure.server(message))
            stop()
        } else if let id = value["id"] as? String {
            if let error = value["error"] as? [String: Any] {
                finish(id, result: .failure(TopicIndexFailure.server(error["message"] as? String ?? "Codex couldn't complete this request.")))
            } else if let result = value["result"] {
                finish(id, result: .success(result))
            }
        } else if let event = value["event"] as? [String: Any], let method = event["method"] as? String,
                  let params = event["params"] as? [String: Any] {
            if method == "account/login/completed" {
                if params["success"] as? Bool == true {
                    loginID = nil
                    signInURL = nil
                    Task { @MainActor in await self.refreshAccount() }
                } else {
                    failure = params["error"] as? String ?? "ChatGPT sign-in didn't complete. Try again."
                    loginID = nil
                    signInURL = nil
                    scheduleIdleStop()
                }
            } else if let threadID = params["threadId"] as? String, threadID == activeThread {
                if method == "item/completed", let item = params["item"] as? [String: Any],
                   item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary",
                   let message = item["text"] as? String {
                    if message.utf8.count <= 1_000_000 { finalText = message }
                    else { finish("turn:" + threadID, result: .failure(TopicIndexFailure.invalidResponse)) }
                } else if method == "turn/completed", let turn = params["turn"] as? [String: Any] {
                    if turn["status"] as? String == "completed", !finalText.isEmpty {
                        finish("turn:" + threadID, result: .success(finalText))
                    } else {
                        let error = turn["error"] as? [String: Any]
                        finish("turn:" + threadID, result: .failure(TopicIndexFailure.server(error?["message"] as? String ?? "Codex didn't finish this paper. Your saved tags were kept.")))
                    }
                }
            }
        }
    }

    private func failPending(_ error: Error) {
        let waiting = pending
        pending.removeAll()
        for reply in waiting.values { reply.timeout.cancel(); reply.continuation.resume(throwing: error) }
    }

    private func scheduleIdleStop() {
        idleTask?.cancel()
        guard loginID == nil else { return }
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            if let self = self, !self.isClassifying { self.stop() }
        }
    }

    private func stop() {
        idleTask?.cancel()
        running = false
        signInURL = nil
        loginID = nil
        failPending(CancellationError())
        #if INKWELL_NATIVE_CODEX
        if nativeExists && !stopping { stopping = true; inkwell_codex_stop() }
        #endif
    }
}
