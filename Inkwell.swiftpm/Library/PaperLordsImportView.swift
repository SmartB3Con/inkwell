import SwiftUI
import WebKit
import PDFKit

private struct PaperLordsPaper: Decodable, Identifiable {
    let id: String
    let subject: String
    let unit: String
    let session: String
    let type: String
    let link: String
}

/// The website loads its own public catalog. Observe its response in a web view,
/// so the app does not contain a site credential or a stale copy of the archive.
@MainActor private final class PaperLordsCatalog: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    @Published var papers: [PaperLordsPaper] = []
    @Published var error: String?
    private var web: WKWebView?
    func start() {
        guard web == nil else { return }
        let controller = WKUserContentController()
        let script = """
        (() => {
          const original = window.fetch;
          window.fetch = async (...args) => {
            const response = await original(...args);
            try {
              if (response.url.includes('/rest/v1/papers')) {
                response.clone().json().then(data => {
                  if (Array.isArray(data)) window.webkit.messageHandlers.papers.postMessage(JSON.stringify(data));
                }).catch(() => {});
              }
            } catch (_) {}
            return response;
          };
        })();
        """
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(self, name: "papers")
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        web = view
        view.load(URLRequest(url: URL(string: "https://www.paperlords.org/ial")!))
    }
    func stop() {
        web?.stopLoading()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "papers")
        web = nil
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let data = text.data(using: .utf8), data.count < 10_000_000 else { return }
        do { papers = try JSONDecoder().decode([PaperLordsPaper].self, from: data); error = nil }
        catch { self.error = "PaperLords returned an unexpected catalog format." }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { self.error = error.localizedDescription }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { self.error = error.localizedDescription }
}

struct PaperLordsImportView: View {
    @ObservedObject var store: NoteStore
    let folderID: UUID
    let module: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var catalog = PaperLordsCatalog()
    @State private var subject = "Physics"
    @State private var unit = "U4"
    @State private var selected: Set<String> = []
    @State private var importing = false
    @State private var status = ""
    @State private var failures: [String] = []
    @State private var imported = 0
    @State private var task: Task<Void, Never>?

    private var subjects: [String] { Array(Set(catalog.papers.map(\.subject))).sorted() }
    private var units: [String] { Array(Set(catalog.papers.filter { $0.subject == subject }.map(\.unit))).sorted() }
    private var matches: [PaperLordsPaper] {
        catalog.papers.filter { $0.subject == subject && $0.unit == unit && ($0.type.uppercased().contains("QP") || $0.type.uppercased().contains("QUESTION")) }
            .sorted { $0.session.localizedStandardCompare($1.session) == .orderedDescending }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Subject", selection: $subject) { ForEach(subjects, id: \.self) { Text($0).tag($0) } }
                    Picker("Module", selection: $unit) { ForEach(units, id: \.self) { Text($0).tag($0) } }
                    HStack {
                        Button("Select all") { selected.formUnion(matches.map(\.id)) }
                        Spacer()
                        Button("Clear") { selected.subtract(matches.map(\.id)) }
                    }
                } footer: { Text("Select question papers from multiple sessions. They will be imported into this subject.") }
                Section {
                    if catalog.papers.isEmpty && catalog.error == nil { ProgressView("Loading PaperLords archive…") }
                    if let error = catalog.error { Text(error).foregroundColor(.secondary) }
                    if !catalog.papers.isEmpty && matches.isEmpty { Text("No question papers found for this module.").foregroundColor(.secondary) }
                    ForEach(matches) { paper in
                        Button {
                            if selected.contains(paper.id) { selected.remove(paper.id) } else { selected.insert(paper.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(paper.id) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading) { Text(paper.session); Text("\(paper.subject) · \(paper.unit) · \(paper.type)").font(.caption).foregroundColor(.secondary) }
                            }
                        }.buttonStyle(.plain)
                    }
                } header: { Text("Question papers") }
                if importing || !status.isEmpty { Section { Text(status); if importing { ProgressView() } } }
                if !failures.isEmpty { Section("Couldn’t import") { ForEach(failures, id: \.self) { Text($0).font(.caption) } } }
            }
            .navigationTitle("PaperLords")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(importing ? "Stop" : "Close") { if importing { task?.cancel() } else { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) { Button("Import \(selected.count)") { begin() }.disabled(importing || selected.isEmpty) }
            }
            .onAppear {
                if module.hasPrefix("WPH") { subject = "Physics"; unit = "U" + String(module.suffix(1)) }
                else if module.hasPrefix("WCH") { subject = "Chemistry"; unit = "U" + String(module.suffix(1)) }
                else if module.hasPrefix("WFM") { subject = "Maths"; unit = "FP" + String(module.suffix(1)) }
                else if module == "WME02" { subject = "Maths"; unit = "M2" }
                catalog.start()
            }
            .onDisappear { task?.cancel(); catalog.stop() }
        }
    }
    private func begin() {
        let chosen = catalog.papers.filter { selected.contains($0.id) }
        importing = true; failures = []; imported = 0
        task = Task { @MainActor in
            defer { importing = false }
            for (index, paper) in chosen.enumerated() {
                if Task.isCancelled { break }
                status = "Importing \(index + 1) of \(chosen.count) · \(paper.session)"
                guard let url = URL(string: paper.link), url.scheme == "https" else { failures.append(paper.session); continue }
                do {
                    let (temporary, response) = try await URLSession.shared.download(from: url)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let document = PDFDocument(url: temporary), document.pageCount > 0 else { throw URLError(.cannotDecodeContentData) }
                    let name = "\(paper.subject) \(paper.unit) \(paper.session) QP.pdf".replacingOccurrences(of: "/", with: "-")
                    let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                    let destination = local.appendingPathComponent(name)
                    try FileManager.default.moveItem(at: temporary, to: destination)
                    let origin = ImportOrigin(place: "PaperLords", fileName: name)
                    let note = store.importPDF(at: destination, folderID: folderID, origin: origin)
                    try? FileManager.default.removeItem(at: local)
                    if note == nil { failures.append(paper.session) }
                    else { imported += 1; selected.remove(paper.id) }
                } catch { if !Task.isCancelled { failures.append(paper.session) } }
            }
            status = "Imported \(imported) papers" + (Task.isCancelled ? " · stopped" : "")
        }
    }
}
