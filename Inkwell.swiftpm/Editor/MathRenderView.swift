import SwiftUI
import WebKit

/// KaTeX (MIT) is bundled with the app; it renders LaTeX offline.
enum KaTeXAssets {
    private static let version = "0.16.22"

    static func bundleDirectory() -> URL? {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "KaTeX", withExtension: nil) { return url }
        #endif
        return Bundle.main.url(forResource: "KaTeX", withExtension: nil)
    }

    /// A writable copy (WKWebView needs our HTML file next to the KaTeX files).
    static func workingDirectory() -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let target = caches.appendingPathComponent("KaTeX", isDirectory: true)
        let marker = target.appendingPathComponent("version.txt")
        if (try? String(contentsOf: marker, encoding: .utf8)) == version { return target }
        guard let source = bundleDirectory() else { return nil }
        try? fm.removeItem(at: target)
        do {
            try fm.copyItem(at: source, to: target)
            try version.write(to: marker, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        return target
    }

    static func page(latex: String, fontSize: CGFloat, colorHex: String, backgroundHex: String?) -> String {
        let encoded = (try? String(data: JSONEncoder().encode(latex), encoding: .utf8)) ?? "\"\""
        let background = backgroundHex.map { "#\($0)" } ?? "transparent"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <link rel="stylesheet" href="katex.min.css"><script src="katex.min.js"></script>
        <style>
        html,body{margin:0;padding:0;background:\(background);}
        body{display:flex;justify-content:center;align-items:center;min-height:100vh;}
        #m{display:inline-block;padding:6px 10px;color:#\(colorHex);font-size:\(Int(fontSize))px;}
        .katex-display{margin:0;}
        </style></head><body><div id="m"></div><script>
        try { katex.render(\(encoded), document.getElementById('m'), {throwOnError:false, displayMode:true}); }
        catch (e) { document.getElementById('m').textContent = \(encoded); }
        </script></body></html>
        """
    }
}

/// Renders LaTeX in a web view and can snapshot the result as a picture for the page.
final class MathRenderer: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published private(set) var isReady = false
    private let fileName = "render-\(UUID().uuidString).html"

    override init() {
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 160), configuration: WKWebViewConfiguration())
        super.init()
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = self
    }

    var isAvailable: Bool { KaTeXAssets.bundleDirectory() != nil }

    func render(_ latex: String, fontSize: CGFloat = 30, colorHex: String = "000000", backgroundHex: String? = nil) {
        guard let directory = KaTeXAssets.workingDirectory() else { return }
        let url = directory.appendingPathComponent(fileName)
        let html = KaTeXAssets.page(latex: latex, fontSize: fontSize, colorHex: colorHex, backgroundHex: backgroundHex)
        guard (try? html.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        isReady = false
        webView.loadFileURL(url, allowingReadAccessTo: directory)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
    }

    /// The rendered maths as an image, plus its size in points.
    func snapshot(completion: @escaping (UIImage?, CGSize) -> Void) {
        let script = "(() => { const r = document.getElementById('m').getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self = self,
                  let values = result as? [Double], values.count == 4, values[2] > 1, values[3] > 1 else {
                completion(nil, .zero)
                return
            }
            let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            let configuration = WKSnapshotConfiguration()
            configuration.rect = rect
            configuration.snapshotWidth = NSNumber(value: Double(rect.width) * 3)
            self.webView.takeSnapshot(with: configuration) { image, _ in
                completion(image, rect.size)
            }
        }
    }
}

struct MathPreview: UIViewRepresentable {
    let renderer: MathRenderer

    func makeUIView(context: Context) -> WKWebView { renderer.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
