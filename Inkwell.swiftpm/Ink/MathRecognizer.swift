import CoreML
import UIKit

/// Handwritten maths → LaTeX, fully on the iPad.
///
/// Model: Texo / FormulaNet (alephpi/FormulaNet, AGPL-3.0), an HGNetV2 image encoder with a small
/// MBart decoder, converted to Core ML by tools/convert_math_model.py. Runs on the Neural Engine.
final class MathRecognizer {
    static let shared = MathRecognizer()

    private struct Config: Decodable {
        let imageSize: Int
        let mean: Float
        let std: Float
        let maxLength: Int
        let startToken: Int
        let endToken: Int
        let padToken: Int
        let specialTokens: [Int]
    }

    enum RecognizerError: LocalizedError {
        case missingModel, badOutput

        var errorDescription: String? {
            switch self {
            case .missingModel: return "The maths model isn't included in this build."
            case .badOutput: return "The maths model returned something unexpected."
            }
        }
    }

    private let queue = DispatchQueue(label: "inkwell.math", qos: .userInitiated)
    private var encoder: MLModel?
    private var decoder: MLModel?
    private var vocab: [String] = []
    private var config: Config?

    static var resourceDirectory: URL? {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "MathModel", withExtension: nil) { return url }
        #endif
        return Bundle.main.url(forResource: "MathModel", withExtension: nil)
    }

    var isAvailable: Bool { Self.resourceDirectory != nil }

    /// Calls back on the main thread with LaTeX such as `x ^ { 2 } + \frac { 1 } { 2 }`.
    func recognize(_ image: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            let result = Result { try self.run(image) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: Loading

    private func load() throws {
        guard encoder == nil else { return }
        guard let directory = Self.resourceDirectory else { throw RecognizerError.missingModel }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        encoder = try MLModel(contentsOf: directory.appendingPathComponent("MathEncoder.mlmodelc"), configuration: configuration)
        decoder = try MLModel(contentsOf: directory.appendingPathComponent("MathDecoder.mlmodelc"), configuration: configuration)
        vocab = try JSONDecoder().decode([String].self, from: Data(contentsOf: directory.appendingPathComponent("vocab.json")))
        config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: directory.appendingPathComponent("math_model.json")))
    }

    // MARK: Inference

    private func run(_ image: CGImage) throws -> String {
        try load()
        guard let encoder = encoder, let decoder = decoder, let config = config else { throw RecognizerError.missingModel }

        let pixels = try preprocess(image, config: config)
        let encoded = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["pixel_values": pixels]))
        guard let rawHidden = encoded.featureValue(for: "hidden")?.multiArrayValue else { throw RecognizerError.badOutput }
        let hidden = try float32(rawHidden)

        let length = config.maxLength
        let ids = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
        let idPointer = ids.dataPointer.bindMemory(to: Int32.self, capacity: length)
        for i in 0..<length { idPointer[i] = Int32(config.padToken) }
        idPointer[0] = Int32(config.startToken)

        var tokens = [config.startToken]
        while tokens.count < length {
            let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "input_ids": ids,
                "encoder_hidden_states": hidden
            ]))
            guard let logits = output.featureValue(for: "logits")?.multiArrayValue else { throw RecognizerError.badOutput }
            let next = argmax(logits, position: tokens.count - 1)
            tokens.append(next)
            if next == config.endToken { break }
            idPointer[tokens.count - 1] = Int32(next)
        }

        let special = Set(config.specialTokens)
        return tokens
            .filter { !special.contains($0) && $0 < vocab.count }
            .map { vocab[$0] }
            .joined(separator: " ")
    }

    private func argmax(_ logits: MLMultiArray, position: Int) -> Int {
        let shape = logits.shape.map { $0.intValue }
        let strides = logits.strides.map { $0.intValue }
        let vocabSize = shape.last ?? 0
        let rowStart = position * strides[strides.count - 2]
        let step = strides[strides.count - 1]
        var best = 0
        var bestValue = -Float.greatestFiniteMagnitude

        switch logits.dataType {
        case .float16:
            let pointer = logits.dataPointer.bindMemory(to: Float16.self, capacity: logits.count)
            for v in 0..<vocabSize {
                let value = Float(pointer[rowStart + v * step])
                if value > bestValue { bestValue = value; best = v }
            }
        case .double:
            let pointer = logits.dataPointer.bindMemory(to: Double.self, capacity: logits.count)
            for v in 0..<vocabSize {
                let value = Float(pointer[rowStart + v * step])
                if value > bestValue { bestValue = value; best = v }
            }
        default:
            let pointer = logits.dataPointer.bindMemory(to: Float.self, capacity: logits.count)
            for v in 0..<vocabSize {
                let value = pointer[rowStart + v * step]
                if value > bestValue { bestValue = value; best = v }
            }
        }
        return best
    }

    /// The decoder takes Float32; the encoder may hand back Float16.
    private func float32(_ array: MLMultiArray) throws -> MLMultiArray {
        guard array.dataType != .float32 else { return array }
        let copy = try MLMultiArray(shape: array.shape, dataType: .float32)
        let target = copy.dataPointer.bindMemory(to: Float.self, capacity: array.count)
        for i in 0..<array.count {
            target[i] = array[i].floatValue
        }
        return copy
    }

    // MARK: Preprocessing (same steps as the model's training / Texo-web)

    private func preprocess(_ image: CGImage, config: Config) throws -> MLMultiArray {
        let width = image.width
        let height = image.height
        var grey = [UInt8](repeating: 255, count: width * height)
        let drew: Bool = grey.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { throw RecognizerError.badOutput }

        // White ink on dark paper → invert.
        let dark = grey.reduce(0) { $0 + ($1 < 200 ? 1 : 0) }
        if dark * 2 >= grey.count {
            for i in grey.indices { grey[i] = 255 - grey[i] }
        }

        // Crop to the ink.
        let low = Int(grey.min() ?? 0)
        let high = Int(grey.max() ?? 255)
        var minX = width, minY = height, maxX = 0, maxY = 0
        if high > low {
            for y in 0..<height {
                for x in 0..<width {
                    let normalised = (Int(grey[y * width + x]) - low) * 255 / (high - low)
                    if normalised < 200 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
        }
        if maxX <= minX || maxY <= minY {
            minX = 0; minY = 0; maxX = width - 1; maxY = height - 1
        }
        let cropW = maxX - minX + 1
        let cropH = maxY - minY + 1

        // Fit into the square, keeping the shape, centred on black.
        let size = config.imageSize
        var scale = Double(size) / Double(min(cropW, cropH))
        var newW = Int((Double(cropW) * scale).rounded())
        var newH = Int((Double(cropH) * scale).rounded())
        if newW > size || newH > size {
            let ratio = min(Double(size) / Double(newW), Double(size) / Double(newH))
            newW = Int((Double(newW) * ratio).rounded())
            newH = Int((Double(newH) * ratio).rounded())
        }
        newW = max(1, min(size, newW))
        newH = max(1, min(size, newH))
        scale = Double(newW) / Double(cropW)
        let padX = (size - newW) / 2
        let padY = (size - newH) / 2

        var canvas = [Float](repeating: 0, count: size * size)
        for y in 0..<newH {
            let sy = min(Double(cropH - 1), max(0, (Double(y) + 0.5) / (Double(newH) / Double(cropH)) - 0.5))
            let y0 = Int(sy), y1 = min(cropH - 1, y0 + 1)
            let fy = Float(sy - Double(y0))
            for x in 0..<newW {
                let sx = min(Double(cropW - 1), max(0, (Double(x) + 0.5) / (Double(newW) / Double(cropW)) - 0.5))
                let x0 = Int(sx), x1 = min(cropW - 1, x0 + 1)
                let fx = Float(sx - Double(x0))
                func px(_ xx: Int, _ yy: Int) -> Float { Float(grey[(minY + yy) * width + (minX + xx)]) }
                let top = px(x0, y0) * (1 - fx) + px(x1, y0) * fx
                let bottom = px(x0, y1) * (1 - fx) + px(x1, y1) * fx
                canvas[(y + padY) * size + (x + padX)] = top * (1 - fy) + bottom * fy
            }
        }

        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: size), NSNumber(value: size)], dataType: .float32)
        let pointer = array.dataPointer.bindMemory(to: Float.self, capacity: 3 * size * size)
        let plane = size * size
        for i in 0..<plane {
            let value = (canvas[i] / 255 - config.mean) / config.std
            pointer[i] = value
            pointer[plane + i] = value
            pointer[2 * plane + i] = value
        }
        _ = scale
        return array
    }
}
