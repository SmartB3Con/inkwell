import SwiftUI
import UIKit

enum EditorTool: String, CaseIterable, Identifiable, Codable {
    case text, pen, pencil, highlighter, eraser, lasso, hand

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text: return "Text"
        case .pen: return "Pen"
        case .pencil: return "Pencil"
        case .highlighter: return "Highlighter"
        case .eraser: return "Eraser"
        case .lasso: return "Lasso"
        case .hand: return "Hand"
        }
    }

    var symbol: String {
        switch self {
        case .text: return "textformat"
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .hand: return "hand.raised"
        }
    }

    var isInk: Bool { self == .pen || self == .pencil || self == .highlighter }
    var hasSettings: Bool { isInk || self == .eraser }
}

/// Notability-style presets: three favourite colours and three thicknesses per tool.
struct InkPreset: Codable, Equatable {
    var colors: [String]
    var widths: [Float]
    var colorIndex: Int
    var widthIndex: Int
    var style: UInt8

    var colorHex: String {
        colors.indices.contains(colorIndex) ? colors[colorIndex] : (colors.first ?? "000000")
    }

    var width: Float {
        widths.indices.contains(widthIndex) ? widths[widthIndex] : (widths.first ?? 2)
    }

    var penStyle: PenStyle { PenStyle(rawValue: style) ?? .ballpoint }
}

/// Current tool, presets and Pencil / ink preferences. Persisted between launches.
final class ToolState: ObservableObject {
    static let penPalette: [String] = [
        "000000", "48484A", "8E8E93", "1F5FD6", "0A84FF", "30B0C7",
        "1E9E4A", "34C759", "FFCC00", "FF9500", "E0262B", "FF2D78",
        "AF52DE", "8E5A2B", "FFFFFF"
    ]
    static let highlighterPalette: [String] = [
        "FFE45C", "FFB35C", "8BE38F", "7FD4FF", "FF9ACB", "C9A7FF"
    ]
    static let eraserSizes: [CGFloat] = [5, 10, 20]

    @Published var tool: EditorTool = .pen {
        didSet {
            // A squeeze only borrows the eraser: double-tap still swaps your last two tools.
            if tool != oldValue && toolBeforeSqueeze == nil { previousTool = oldValue }
            persist()
        }
    }
    @Published var pen = InkPreset(colors: ["000000", "1F5FD6", "E0262B"], widths: [1.6, 2.6, 4.2], colorIndex: 0, widthIndex: 1, style: PenStyle.ballpoint.rawValue) { didSet { persist() } }
    @Published var pencil = InkPreset(colors: ["2C2C2E", "1F5FD6", "E0262B"], widths: [1.4, 2.4, 4.0], colorIndex: 0, widthIndex: 1, style: 0) { didSet { persist() } }
    @Published var highlighter = InkPreset(colors: ["FFE45C", "8BE38F", "FF9ACB"], widths: [10, 16, 24], colorIndex: 0, widthIndex: 1, style: 0) { didSet { persist() } }
    @Published var partialEraser = true { didSet { persist() } }
    @Published var eraserSizeIndex = 1 { didSet { persist() } }
    @Published var pressureSensitivity = true { didSet { persist() } }
    @Published var predictiveInk = false { didSet { persist() } }
    @Published var shapeRecognition = true { didSet { persist() } }
    @Published var shapeAlignment = true { didSet { persist() } }
    @Published var fingerDrawing = false { didSet { persist() } }
    @Published var undoGestures = true { didSet { persist() } }
    @Published var autoAddPages = true { didSet { persist() } }
    /// New text boxes start like the last one you styled.
    @Published var textStyle = TextBoxStyle() { didSet { persist() } }
    @Published var textSize: CGFloat = 18 { didSet { persist() } }
    @Published var textColor: String? = nil { didSet { persist() } }

    private(set) var previousTool: EditorTool = .eraser
    /// While you're squeezing: the tool to go back to when you let go.
    private var toolBeforeSqueeze: EditorTool?

    /// The tool switch shown after a Pencil squeeze or double-tap.
    struct PencilSwitch: Equatable {
        /// The tool you had, and the one the Pencil switched to.
        var home: EditorTool
        var borrowed: EditorTool
        /// On `borrowed` right now (false: back on `home`).
        var onBorrowed: Bool
    }

    @Published private(set) var pencilSwitch: PencilSwitch?
    private var switchWork: DispatchWorkItem?

    /// Shows the switch; it stays while you hold a squeeze (`hideAfter` nil).
    private func show(_ change: PencilSwitch, hideAfter delay: TimeInterval?) {
        switchWork?.cancel()
        pencilSwitch = change
        guard let delay = delay else { return }
        let work = DispatchWorkItem { [weak self] in self?.pencilSwitch = nil }
        switchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static let storageKey = "Inkwell.ToolState.v2"

    private struct Stored: Codable {
        var tool: EditorTool
        var pen: InkPreset
        var pencil: InkPreset
        var highlighter: InkPreset
        var partialEraser: Bool
        var eraserSizeIndex: Int
        var pressureSensitivity: Bool
        var predictiveInk: Bool
        var shapeRecognition: Bool
        var shapeAlignment: Bool?
        var fingerDrawing: Bool
        var undoGestures: Bool
        var autoAddPages: Bool?   // optional so settings saved by older versions still load
        var textStyle: TextBoxStyle?
        var textSize: CGFloat?
        var textColor: String?
    }

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        tool = stored.tool
        pen = stored.pen
        pencil = stored.pencil
        highlighter = stored.highlighter
        partialEraser = stored.partialEraser
        eraserSizeIndex = stored.eraserSizeIndex
        pressureSensitivity = stored.pressureSensitivity
        predictiveInk = stored.predictiveInk
        shapeRecognition = stored.shapeRecognition
        shapeAlignment = stored.shapeAlignment ?? true
        fingerDrawing = stored.fingerDrawing
        undoGestures = stored.undoGestures
        autoAddPages = stored.autoAddPages ?? true
        textStyle = stored.textStyle ?? TextBoxStyle()
        textSize = stored.textSize ?? 18
        textColor = stored.textColor
    }

    private func persist() {
        let stored = Stored(
            tool: toolBeforeSqueeze ?? tool, pen: pen, pencil: pencil, highlighter: highlighter,
            partialEraser: partialEraser, eraserSizeIndex: eraserSizeIndex,
            pressureSensitivity: pressureSensitivity, predictiveInk: predictiveInk,
            shapeRecognition: shapeRecognition, shapeAlignment: shapeAlignment, fingerDrawing: fingerDrawing,
            undoGestures: undoGestures,
            autoAddPages: autoAddPages,
            textStyle: textStyle,
            textSize: textSize,
            textColor: textColor
        )
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    // MARK: Presets

    func preset(for tool: EditorTool) -> InkPreset? {
        switch tool {
        case .pen: return pen
        case .pencil: return pencil
        case .highlighter: return highlighter
        default: return nil
        }
    }

    func updatePreset(_ tool: EditorTool, _ change: (inout InkPreset) -> Void) {
        switch tool {
        case .pen: change(&pen)
        case .pencil: change(&pencil)
        case .highlighter: change(&highlighter)
        default: break
        }
    }

    /// Changes the colour stored in the active favourite slot.
    func setColor(hex: String, for tool: EditorTool) {
        updatePreset(tool) { preset in
            if preset.colors.indices.contains(preset.colorIndex) {
                preset.colors[preset.colorIndex] = hex
            }
        }
    }

    /// Changes the thickness stored in the active size slot.
    func setWidth(_ width: Float, for tool: EditorTool) {
        updatePreset(tool) { preset in
            if preset.widths.indices.contains(preset.widthIndex) {
                preset.widths[preset.widthIndex] = width
            }
        }
    }

    func widthRange(for tool: EditorTool) -> ClosedRange<Float> {
        tool == .highlighter ? 4...40 : 0.6...12
    }

    var currentEraserSize: CGFloat {
        Self.eraserSizes[min(max(eraserSizeIndex, 0), Self.eraserSizes.count - 1)]
    }

    var inkConfig: InkToolConfig {
        var config = InkToolConfig()
        switch tool {
        case .pen, .pencil, .highlighter:
            let preset = self.preset(for: tool) ?? pen
            config.mode = .ink
            config.kind = tool == .pen ? .pen : (tool == .pencil ? .pencil : .highlighter)
            config.style = tool == .pen ? preset.penStyle : .ballpoint
            config.color = InkColor.rgb(hex: preset.colorHex)
            config.width = preset.width
        case .eraser:
            config.mode = .eraser
        case .lasso:
            config.mode = .lasso
        case .text:
            config.mode = .text
        case .hand:
            config.mode = .none
        }
        config.pressure = pressureSensitivity
        config.prediction = predictiveInk
        config.shapeRecognition = shapeRecognition
        config.shapeAlignment = shapeAlignment
        config.partialEraser = partialEraser
        config.eraserSize = currentEraserSize
        config.fingerDrawing = fingerDrawing
        return config
    }

    // MARK: Apple Pencil gestures

    /// Double-tap: back to the tool you used before this one (and again to come back).
    func handleDoubleTap() {
        let from = tool
        tool = previousTool == tool ? .pen : previousTool
        show(PencilSwitch(home: from, borrowed: tool, onBorrowed: true), hideAfter: 1.1)
    }

    /// Squeeze: the eraser only while you squeeze. Let go and you're back on the tool you had.
    /// (Squeezing while on the eraser borrows your last tool the same way.) iPadOS sometimes
    /// reports letting go as "cancelled"; that counts too.
    func handleSqueeze(_ phase: PencilSqueezePhase) {
        switch phase {
        case .began:
            // Already squeezing: the last squeeze's end never arrived, so this one's end ends both.
            guard toolBeforeSqueeze == nil else { return }
            toolBeforeSqueeze = tool
            tool = tool == .eraser ? (previousTool == .eraser ? .pen : previousTool) : .eraser
            show(PencilSwitch(home: toolBeforeSqueeze ?? .pen, borrowed: tool, onBorrowed: true), hideAfter: 30)
        case .ended, .cancelled:
            endSqueeze()
        }
    }

    /// Back to the tool you had before the squeeze (also when you leave the note mid-squeeze).
    func endSqueeze() {
        guard let back = toolBeforeSqueeze else { return }
        let borrowed = tool
        tool = back
        toolBeforeSqueeze = nil
        persist()
        // The highlight slides back to your tool, then the switch fades.
        show(PencilSwitch(home: back, borrowed: borrowed, onBorrowed: false), hideAfter: 0.65)
    }
}
