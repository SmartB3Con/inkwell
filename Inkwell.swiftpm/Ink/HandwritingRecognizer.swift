import UIKit
import Vision

/// On-device handwriting recognition (Apple Vision). Nothing leaves the iPad.
enum HandwritingRecognizer {

    /// Renders the selected ink as black-on-white, which is what Vision reads best.
    static func render(strokes: [InkStroke], bounds: CGRect) -> CGImage? {
        guard !strokes.isEmpty, !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return nil }
        let padding: CGFloat = 24
        let longest = max(bounds.width, bounds.height) + padding * 2
        let scale = max(1.5, min(5, 1800 / longest))
        let size = CGSize(width: (bounds.width + padding * 2) * scale, height: (bounds.height + padding * 2) * scale)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: padding - bounds.minX, y: padding - bounds.minY)
            cg.setFillColor(UIColor.black.cgColor)
            for stroke in strokes where stroke.kind != .highlighter {
                cg.addPath(InkGeometry.path(for: stroke))
                cg.fillPath()
            }
        }
        return image.cgImage
    }

    /// Calls back on the main thread with the recognised text (lines separated by "\n").
    static func recognize(image: CGImage?, math: Bool, completion: @escaping (String?) -> Void) {
        guard let image = image else {
            completion(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = !math
            request.recognitionLanguages = ["en-US"]

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let observations = request.results ?? []
            let text = joinLines(observations)
            DispatchQueue.main.async { completion(text) }
        }
    }

    /// Vision returns boxes in no particular order: group them into lines, top to bottom.
    private static func joinLines(_ observations: [VNRecognizedTextObservation]) -> String {
        let sorted = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var lines: [[VNRecognizedTextObservation]] = []
        for observation in sorted {
            if let reference = lines.last?.first,
               abs(reference.boundingBox.midY - observation.boundingBox.midY)
                < max(reference.boundingBox.height, observation.boundingBox.height) * 0.5 {
                lines[lines.count - 1].append(observation)
            } else {
                lines.append([observation])
            }
        }
        return lines.map { line in
            line.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
        }
        .joined(separator: "\n")
    }
}
