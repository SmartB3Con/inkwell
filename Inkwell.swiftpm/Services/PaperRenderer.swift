import UIKit
import PDFKit

/// Draws the paper templates (blank / lined / grid / dotted) as real PDF pages.
/// Lines are kept light and thin so the page reads bright white and the ink pops.
enum PaperRenderer {

    /// `spacing` overrides the line / grid pitch (notes imported from Notability keep theirs).
    static func pdfData(style: PaperStyle, color: PaperColor, size: CGSize, spacing: CGFloat? = nil) -> Data {
        let bounds = CGRect(origin: .zero, size: size)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        return renderer.pdfData { ctx in
            ctx.beginPage()
            drawBackground(style: style, color: color, in: bounds, context: ctx.cgContext, spacing: spacing)
        }
    }

    static func makePage(style: PaperStyle, color: PaperColor, size: CGSize, spacing: CGFloat? = nil) -> PDFPage {
        let data = pdfData(style: style, color: color, size: size, spacing: spacing)
        let document = PDFDocument(data: data) ?? PDFDocument()
        if let page = document.page(at: 0) {
            return page
        }
        return PDFPage()
    }

    private static func drawBackground(style: PaperStyle, color: PaperColor, in rect: CGRect, context cg: CGContext, spacing custom: CGFloat? = nil) {
        cg.setFillColor(color.uiColor.cgColor)
        cg.fill(rect)

        switch style {
        case .blank:
            break

        case .lined:
            let spacing: CGFloat = custom ?? 28
            cg.setStrokeColor(UIColor(red: 0.72, green: 0.81, blue: 0.93, alpha: 1).cgColor)
            cg.setLineWidth(0.6)
            var y: CGFloat = custom ?? 76
            while y < rect.height - 24 {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: rect.width, y: y))
                y += spacing
            }
            cg.strokePath()

        case .grid:
            let spacing: CGFloat = custom ?? 22
            cg.setStrokeColor(UIColor(red: 0.84, green: 0.87, blue: 0.92, alpha: 1).cgColor)
            cg.setLineWidth(0.5)
            var x: CGFloat = spacing
            while x < rect.width {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x, y: rect.height))
                x += spacing
            }
            var y: CGFloat = spacing
            while y < rect.height {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: rect.width, y: y))
                y += spacing
            }
            cg.strokePath()

        case .dotted:
            let spacing: CGFloat = custom ?? 22
            let radius: CGFloat = 0.9
            cg.setFillColor(UIColor(red: 0.70, green: 0.74, blue: 0.80, alpha: 1).cgColor)
            var y: CGFloat = spacing
            while y < rect.height {
                var x: CGFloat = spacing
                while x < rect.width {
                    cg.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
        }
    }
}
