import UIKit
import WebKit

/// Word documents (.docx, .doc) as PDF pages, the way Notability imports them: iOS's own
/// document viewer (inside WebKit, offline) lays the document out, and it's printed onto
/// US Letter pages that you can write on.
@MainActor
final class DocumentConverter: NSObject, WKNavigationDelegate {
    nonisolated static let fileExtensions: Set<String> = ["docx", "doc"]

    private let webView: WKWebView
    private var loaded: CheckedContinuation<Bool, Never>?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 612, height: 792), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    /// The PDF of the document at `url` (a local file Inkwell can read), or nil.
    static func pdf(from url: URL) async -> Data? {
        await DocumentConverter().convert(url)
    }

    private func convert(_ url: URL) async -> Data? {
        // In the window (off to the side, where it can't be seen) so WebKit lays it out.
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        webView.frame.origin = CGPoint(x: -10_000, y: 0)
        window?.addSubview(webView)
        defer { webView.removeFromSuperview() }

        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            self?.finish(false)
        }
        let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            loaded = continuation
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        timeout.cancel()
        guard ok else { return nil }
        try? await Task.sleep(nanoseconds: 400_000_000)   // let the layout settle
        return render()
    }

    private func finish(_ ok: Bool) {
        guard let continuation = loaded else { return }
        loaded = nil
        continuation.resume(returning: ok)
    }

    private func render() -> Data? {
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = PageRenderer(paper: paper, margin: 36)
        renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
        let count = min(renderer.numberOfPages, 2_000)
        guard count > 0 else { return nil }
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: count))
        for index in 0..<count {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: index, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    /// Nothing is fetched from the internet (a document's links or web pictures).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(scheme == "http" || scheme == "https" ? .cancel : .allow)
    }
}

/// Prints onto pages of one size, with a margin all round.
private final class PageRenderer: UIPrintPageRenderer {
    private let paper: CGRect
    private let margin: CGFloat

    init(paper: CGRect, margin: CGFloat) {
        self.paper = paper
        self.margin = margin
        super.init()
    }

    override var paperRect: CGRect { paper }
    override var printableRect: CGRect { paper.insetBy(dx: margin, dy: margin) }
}
