import UIKit
import PDFKit

enum ShareKind {
    case pdf, images, inkwell
}

/// Renders notes (PDF page + objects + vector ink) for thumbnails and export.
/// Everything in here is free of shared mutable state so it can run on a background queue.
enum NoteExporter {

    // MARK: Files

    static var exportRoot: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("InkwellExports", isDirectory: true)
    }

    static func makeExportDirectory() -> URL {
        let dir = exportRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func safeName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = title.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Note" : cleaned
    }

    static func pageRect(_ page: PDFPage) -> CGRect {
        CGRect(origin: .zero, size: page.bounds(for: .cropBox).size)
    }

    // MARK: Entry point

    static func export(kind: ShareKind, meta: NoteMeta, paths: NotePaths, strokes: [UUID: [InkStroke]]?) -> [URL]? {
        switch kind {
        case .pdf:
            return exportPDF(meta: meta, paths: paths, strokes: strokes).map { [$0] }
        case .images:
            return exportImages(meta: meta, paths: paths, strokes: strokes)
        case .inkwell:
            return InkwellCodec.export(meta: meta, paths: paths).map { [$0] }
        }
    }

    // MARK: Page drawing

    /// Draws a whole page into a UIKit-oriented context (origin top-left):
    /// PDF content, then images/text boxes, then vector ink on top.
    static func drawPage(
        page: PDFPage,
        rect: CGRect,
        strokes: [InkStroke],
        objects: [PageObject],
        paths: NotePaths,
        in cg: CGContext
    ) {
        cg.saveGState()
        cg.setFillColor(UIColor.white.cgColor)
        cg.fill(rect)
        cg.translateBy(x: 0, y: rect.height)
        cg.scaleBy(x: 1, y: -1)
        page.draw(with: .cropBox, to: cg)
        cg.restoreGState()

        for object in objects {
            switch object.kind {
            case .image, .math:
                if let image = UIImage(contentsOfFile: paths.image(object.id).path) {
                    image.draw(in: object.frame)
                }
            case .text:
                let style = object.textStyle ?? TextBoxStyle()
                if style.fillHex != nil || style.borderHex != nil {
                    let box = UIBezierPath(roundedRect: object.frame, cornerRadius: 6)
                    if let fill = style.fillHex {
                        UIColor(hex: fill).setFill()
                        box.fill()
                    }
                    if let border = style.borderHex {
                        UIColor(hex: border).setStroke()
                        box.lineWidth = 1.5
                        box.stroke()
                    }
                }
                let attributes = style.attributes(size: object.fontSize, colorHex: object.colorHex)
                (object.text as NSString).draw(in: object.frame.insetBy(dx: 6, dy: 6), withAttributes: attributes)
            }
        }

        cg.saveGState()
        InkGeometry.draw(strokes, in: cg)
        cg.restoreGState()
    }

    static func thumbnail(
        page: PDFPage,
        strokes: [InkStroke],
        objects: [PageObject],
        paths: NotePaths,
        width: CGFloat,
        pixelScale: CGFloat = 2
    ) -> UIImage {
        let rect = pageRect(page)
        let scale = width / max(rect.width, 1)
        let size = CGSize(width: width, height: (rect.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = pixelScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.scaleBy(x: scale, y: scale)
            drawPage(page: page, rect: rect, strokes: strokes, objects: objects, paths: paths, in: cg)
        }
    }

    // MARK: PDF (ink stays vector)

    static func exportPDF(meta: NoteMeta, paths: NotePaths, strokes: [UUID: [InkStroke]]?) -> URL? {
        guard let document = PDFDocument(url: paths.pdf),
              document.pageCount > 0,
              let firstPage = document.page(at: 0) else { return nil }

        let ink = strokes ?? InkStorage.loadAll(meta: meta, paths: paths)
        let url = makeExportDirectory().appendingPathComponent(safeName(meta.title) + ".pdf")

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: meta.title,
            kCGPDFContextCreator as String: "Inkwell"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect(firstPage), format: format)

        do {
            try renderer.writePDF(to: url) { ctx in
                for index in 0..<document.pageCount {
                    guard let page = document.page(at: index) else { continue }
                    let rect = pageRect(page)
                    ctx.beginPage(withBounds: rect, pageInfo: [:])
                    let pageID: UUID? = index < meta.pages.count ? meta.pages[index].id : nil
                    drawPage(
                        page: page,
                        rect: rect,
                        strokes: pageID.flatMap { ink[$0] } ?? [],
                        objects: pageID.map { id in meta.objects.filter { $0.pageID == id } } ?? [],
                        paths: paths,
                        in: ctx.cgContext
                    )
                }
            }
            return url
        } catch {
            return nil
        }
    }

    // MARK: PNG pages

    static func exportImages(meta: NoteMeta, paths: NotePaths, strokes: [UUID: [InkStroke]]?) -> [URL]? {
        guard let document = PDFDocument(url: paths.pdf), document.pageCount > 0 else { return nil }
        let ink = strokes ?? InkStorage.loadAll(meta: meta, paths: paths)
        let dir = makeExportDirectory()
        let base = safeName(meta.title)
        var urls: [URL] = []

        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let rect = pageRect(page)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: rect.size, format: format)
            let pageID: UUID? = index < meta.pages.count ? meta.pages[index].id : nil
            let image = renderer.image { ctx in
                drawPage(
                    page: page,
                    rect: rect,
                    strokes: pageID.flatMap { ink[$0] } ?? [],
                    objects: pageID.map { id in meta.objects.filter { $0.pageID == id } } ?? [],
                    paths: paths,
                    in: ctx.cgContext
                )
            }
            guard let data = image.pngData() else { continue }
            let url = dir.appendingPathComponent("\(base) - \(index + 1).png")
            if (try? data.write(to: url)) != nil {
                urls.append(url)
            }
        }
        return urls.isEmpty ? nil : urls
    }
}
