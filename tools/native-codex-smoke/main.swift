import Foundation
import UIKit

private final class NativeMessages: @unchecked Sendable {
    let lock = NSLock()
    var values: [[String: Any]] = []
    func append(_ value: [String: Any]) { lock.lock(); values.append(value); lock.unlock() }
    func reset() { lock.lock(); values.removeAll(); lock.unlock() }
    func contains(_ test: ([String: Any]) -> Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }; return values.contains(where: test)
    }
}
private let messages = NativeMessages()
private let callback: @convention(c) (UnsafePointer<CChar>?) -> Void = { pointer in
    guard let pointer = pointer, let data = String(cString: pointer).data(using: .utf8),
          let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    if let error = value["nativeError"] as? String { fputs("native error: \(error)\n", stderr) }
    messages.append(value)
}
func require(_ test: @autoclosure () -> Bool, _ message: String) {
    guard test() else { fputs("error: \(message)\n", stderr); exit(1) }
}
func wait(_ message: String, seconds: TimeInterval = 30, for test: @escaping ([String: Any]) -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !messages.contains(test), Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    require(messages.contains(test), message)
}
func send(_ value: [String: Any]) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: value) else { return false }
    return String(decoding: data, as: UTF8.self).withCString { inkwell_codex_request($0) }
}
let home = FileManager.default.temporaryDirectory.appendingPathComponent("inkwell-native-smoke-" + UUID().uuidString)
// Load UIKit before the Rust client reads UIDevice through Objective-C runtime lookup.
print("Native smoke device: \(UIDevice.current.systemName)")
try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
require(home.path.withCString { inkwell_codex_start($0, callback) }, "native engine accepts startup")
wait("native engine reaches ready state") { $0["nativeReady"] as? Bool == true }
require(send(["id": "account", "method": "account/read", "params": ["refreshToken": false]]), "account request accepted")
wait("native account response received without signing in") { $0["id"] as? String == "account" && $0["result"] is [String: Any] }
require(send(["id": "models", "method": "model/list", "params": ["limit": 100, "includeHidden": false]]), "model discovery request accepted")
wait("native model catalog received") {
    guard $0["id"] as? String == "models", let result = $0["result"] as? [String: Any],
          let models = result["data"] as? [[String: Any]] else { return false }
    return !models.isEmpty && models.allSatisfy { $0["model"] is String && $0["displayName"] is String }
}
require(send(["id": "forbidden", "method": "command/exec", "params": ["command": ["echo", "disabled"]]]), "policy test accepted")
wait("command execution rejected before protocol dispatch") {
    $0["id"] as? String == "forbidden" && ($0["error"] as? [String: Any])?["code"] as? Int == -32601
}
// Stop must work even when the bounded command queue has filled up.
for number in 0..<64 { _ = send(["id": "queued-\(number)", "method": "account/read", "params": ["refreshToken": false]]) }
inkwell_codex_stop()
wait("native engine shuts down with queued requests", seconds: 15) { $0["nativeStopped"] as? Bool == true }
messages.reset()
require(home.path.withCString { inkwell_codex_start($0, callback) }, "native engine restarts after idle shutdown")
wait("restarted native engine reaches ready state") { $0["nativeReady"] as? Bool == true }
inkwell_codex_stop()
wait("restarted native engine stops", seconds: 15) { $0["nativeStopped"] as? Bool == true }
print("Native Codex smoke checks passed: startup, account protocol, disabled commands, shutdown and restart.")
