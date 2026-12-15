import SwiftUI
import UIKit

struct ChatGPTRequest: Identifiable {
    let id = UUID()
    let images: [UIImage]
    var prompt: String
    let title: String
}

@MainActor final class ChatGPTBridge: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let role: String
        let text: String
    }
    @Published var messages: [Message] = []
    @Published var busy = false
    @Published var error: String?
    private var work: Task<Void, Never>?

    func reset() { work?.cancel(); work = nil; busy = false; error = nil; messages = [] }
    func send(_ prompt: String, images: [UIImage]) {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        let history = messages.map { ($0.role, $0.text) }
        messages.append(Message(role: "You", text: text))
        busy = true
        error = nil
        work = Task { @MainActor in
            defer { busy = false; work = nil }
            do {
                let answer = try await NativeCodexClient.shared.chat(prompt: text, images: images, history: history)
                guard !Task.isCancelled else { return }
                messages.append(Message(role: "Codex", text: answer))
            } catch is CancellationError { } catch { self.error = error.localizedDescription }
        }
    }
    func cancel() { work?.cancel() }
}

struct ChatGPTPane: View {
    @ObservedObject var bridge: ChatGPTBridge
    let request: ChatGPTRequest?
    let onClose: () -> Void
    @State private var prompt = ""
    @State private var showSettings = false
    private let prompts = ["Explain", "Check my work", "Solve", "Mark it", "Summarise"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "sparkles").foregroundColor(Theme.accent)
                Text("Ask Codex").font(.headline)
                Spacer()
                Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Codex settings")
                Button { bridge.reset() } label: { Image(systemName: "plus.bubble") }.accessibilityLabel("New conversation").disabled(bridge.busy)
                Button(action: onClose) { Image(systemName: "xmark") }.accessibilityLabel("Close")
            }.padding()
            Divider()
            if let request {
                HStack {
                    Image(systemName: "doc.text.image").foregroundColor(Theme.accent)
                    Text(request.title).font(.subheadline)
                    Spacer()
                    Text("\(request.images.count) pages or images").font(.caption).foregroundColor(.secondary)
                }.padding(12)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if bridge.messages.isEmpty { Text("Ask a question about the selected content. Sign in through settings if needed.").foregroundColor(.secondary) }
                        ForEach(bridge.messages) { message in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(message.role).font(.caption.bold()).foregroundColor(Theme.accent)
                                Text(message.text).textSelection(.enabled)
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.inset.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                                .id(message.id)
                        }
                        if bridge.busy { ProgressView("Waiting for Codex…") }
                        if let error = bridge.error { Text(error).font(.caption).foregroundColor(.red) }
                    }.padding()
                }.onChange(of: bridge.messages.count) { _ in
                    if let id = bridge.messages.last?.id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(prompts, id: \.self) { value in Button(value) { prompt = value; send() }.buttonStyle(.bordered) } }.padding(.horizontal)
            }
            HStack {
                TextField("Ask about your note…", text: $prompt, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                if bridge.busy { Button("Stop") { bridge.cancel() } }
                else { Button("Send") { send() }.buttonStyle(.borderedProminent).disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }.padding()
        }
        .frame(width: 400).background(Theme.surface)
        .onAppear { prompt = request?.prompt ?? "" }
        .onChange(of: request?.id) { _ in bridge.reset(); prompt = request?.prompt ?? "" }
        .sheet(isPresented: $showSettings) { NavigationStack { TopicClassifierSettingsView() } }
    }
    private func send() {
        let text = prompt
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        bridge.send(text, images: request?.images ?? [])
        prompt = ""
    }
}
