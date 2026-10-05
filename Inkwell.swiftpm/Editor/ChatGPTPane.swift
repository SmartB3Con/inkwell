import SwiftUI
import WebKit

/// What to show ChatGPT: rendered images of the selection / pages plus a starting prompt.
struct ChatGPTRequest: Identifiable {
    let id = UUID()
    let images: [UIImage]
    var prompt: String
    let title: String
}

/// ChatGPT in a side pane, using chatgpt.com in a web view – no API key, it's your normal
/// ChatGPT account (you sign in once). Inkwell drops your selection and prompt into the chat box.
final class ChatGPTBridge: ObservableObject {
    let webView: WKWebView
    @Published var status: String?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()          // stay signed in
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        reload()
    }

    func reload() {
        if let url = URL(string: "https://chatgpt.com/") {
            webView.load(URLRequest(url: url))
        }
    }

    /// Puts the images (as attachments) and the prompt into ChatGPT's message box.
    /// You press send yourself. The images are also on the clipboard in case the site changed.
    func attach(_ request: ChatGPTRequest) {
        UIPasteboard.general.images = request.images
        let encoded = request.images.compactMap { $0.pngData()?.base64EncodedString() }

        let script = """
        const files = [];
        for (let i = 0; i < images.length; i++) {
          const blob = await (await fetch('data:image/png;base64,' + images[i])).blob();
          files.push(new File([blob], 'inkwell-' + (i + 1) + '.png', { type: 'image/png' }));
        }
        let attached = false;
        const input = document.querySelector('input[type="file"]');
        if (input && files.length) {
          const transfer = new DataTransfer();
          files.forEach(f => transfer.items.add(f));
          input.files = transfer.files;
          input.dispatchEvent(new Event('change', { bubbles: true }));
          attached = true;
        }
        const box = document.querySelector('#prompt-textarea')
          || document.querySelector('[contenteditable="true"]')
          || document.querySelector('textarea');
        if (box) {
          box.focus();
          if (box.tagName === 'TEXTAREA') {
            box.value = prompt;
            box.dispatchEvent(new Event('input', { bubbles: true }));
          } else {
            document.execCommand('insertText', false, prompt);
          }
        }
        return (attached ? 'attached' : 'clipboard') + '|' + (box ? 'prompt' : 'noprompt');
        """

        webView.callAsyncJavaScript(
            script,
            arguments: ["images": encoded, "prompt": request.prompt],
            in: nil,
            in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let value):
                    let text = (value as? String) ?? ""
                    self?.status = text.hasPrefix("attached")
                        ? "Added to ChatGPT – check it and tap send."
                        : "Tap the message box and Paste to add the picture."
                case .failure:
                    self?.status = "Sign in to ChatGPT first, then tap the prompt again. The picture is on your clipboard."
                }
            }
        }
    }
}

struct ChatGPTWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// The side pane: thumbnails of what you're asking about, quick prompts, and ChatGPT itself.
struct ChatGPTPane: View {
    @ObservedObject var bridge: ChatGPTBridge
    let request: ChatGPTRequest?
    let onClose: () -> Void

    @State private var prompt = ""
    @State private var shareItems: ShareItem?

    private let quickPrompts: [(String, String)] = [
        ("Explain", "Explain this clearly, step by step."),
        ("Check my work", "Check my working. Point out any mistakes and show the correct steps."),
        ("Solve", "Solve this and show every step."),
        ("Mark it", "Mark my work like a teacher: check each answer, explain mistakes, give the correct working and a score."),
        ("Summarise", "Summarise these notes into clear bullet points.")
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let request = request {
                requestStrip(request)
                Divider()
            }
            ChatGPTWebView(webView: bridge.webView)
            if let status = bridge.status {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemBackground))
            }
        }
        .frame(width: 400)
        .background(Color(.systemBackground))
        .onAppear { prompt = request?.prompt ?? "" }
        .sheet(item: $shareItems) { item in
            ShareSheet(items: item.urls)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color(red: 0.06, green: 0.64, blue: 0.5))
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 26, height: 26)
            Text("ChatGPT")
                .font(.system(size: 17, weight: .semibold, design: .serif))
            Spacer()
            Button { bridge.reload() } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Reload ChatGPT")
            if let request = request {
                Button { shareToApp(request) } label: { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Send to ChatGPT app")
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }

    private func requestStrip(_ request: ChatGPTRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Array(request.images.prefix(4).enumerated()), id: \.offset) { _, image in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 54)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1)))
                }
                Text(request.title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickPrompts, id: \.0) { item in
                        Button(item.0) {
                            prompt = item.1
                            send(request)
                        }
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.accent.opacity(0.12)))
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Ask anything about this…", text: $prompt)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)
                Button("Add") { send(request) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            }
        }
        .padding(12)
    }

    private func send(_ request: ChatGPTRequest) {
        var updated = request
        updated.prompt = prompt
        bridge.attach(updated)
    }

    /// The native ChatGPT app, through the share sheet.
    private func shareToApp(_ request: ChatGPTRequest) {
        let dir = NoteExporter.makeExportDirectory()
        var urls: [URL] = []
        for (index, image) in request.images.enumerated() {
            let url = dir.appendingPathComponent("Inkwell \(index + 1).png")
            if let data = image.pngData(), (try? data.write(to: url)) != nil {
                urls.append(url)
            }
        }
        UIPasteboard.general.string = prompt
        shareItems = ShareItem(urls: urls)
    }
}
