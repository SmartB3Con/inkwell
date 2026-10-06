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

enum DoubleTapAction: String, CaseIterable, Identifiable, Codable {
    case previousTool, eraser, colors, system, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .previousTool: return "Switch to Previous Tool"
        case .eraser: return "Switch to Eraser"
        case .colors: return "Show Colours"
        case .system: return "Follow System Setting"
        case .off: return "Off"
        }
    }
}

/// The parts of a Pencil Pro squeeze UIKit reports.
enum PencilSqueezePhase {
    case began, ended, cancelled
}

enum SqueezeAction: String, CaseIterable, Identifiable, Codable {
    case toggleEraser, holdToErase, previousTool, colors, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleEraser: return "Toggle Eraser"
        case .holdToErase: return "Hold to Erase"
        case .previousTool: return "Switch to Previous Tool"
        case .colors: return "Show Colours"
        case .off: return "Off"
        }
    }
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
            if tool != oldValue { previousTool = oldValue }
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
    @Published var fingerDrawing = false { didSet { persist() } }
    @Published var undoGestures = true { didSet { persist() } }
    @Published var autoAddPages = true { didSet { persist() } }
    @Published var doubleTapAction: DoubleTapAction = .previousTool { didSet { persist() } }
    @Published var squeezeAction: SqueezeAction = .toggleEraser { didSet { persist() } }

    /// Set by a Pencil gesture to open the colour popover of the current tool.
    @Published var settingsRequest = false

    private(set) var previousTool: EditorTool = .eraser
    private var toolBeforeSqueeze: EditorTool?
    /// A squeeze has started and we're waiting for you to let go.
    private var squeezeDown = false
    /// The squeeze was acted on before its release arrived (see `handleSqueeze`).
    private var squeezeDoneEarly = false
    private var squeezeFallback: DispatchWorkItem?

    /// Short "Eraser" / "Pen" toast after a Pencil double-tap or squeeze.
    @Published var pencilToast: EditorTool?
    private var toastWork: DispatchWorkItem?

    func announce(_ tool: EditorTool) {
        pencilToast = tool
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.pencilToast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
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
        var fingerDrawing: Bool
        var undoGestures: Bool
        var doubleTapAction: DoubleTapAction
        var squeezeAction: SqueezeAction
        var autoAddPages: Bool?   // optional so settings saved by older versions still load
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
        fingerDrawing = stored.fingerDrawing
        undoGestures = stored.undoGestures
        doubleTapAction = stored.doubleTapAction
        squeezeAction = stored.squeezeAction
        autoAddPages = stored.autoAddPages ?? true
    }

    private func persist() {
        let stored = Stored(
            tool: tool, pen: pen, pencil: pencil, highlighter: highlighter,
            partialEraser: partialEraser, eraserSizeIndex: eraserSizeIndex,
            pressureSensitivity: pressureSensitivity, predictiveInk: predictiveInk,
            shapeRecognition: shapeRecognition, fingerDrawing: fingerDrawing,
            undoGestures: undoGestures, doubleTapAction: doubleTapAction, squeezeAction: squeezeAction,
            autoAddPages: autoAddPages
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
        config.partialEraser = partialEraser
        config.eraserSize = currentEraserSize
        config.fingerDrawing = fingerDrawing
        return config
    }

    // MARK: Apple Pencil gestures

    func switchToPrevious() {
        let target = previousTool == tool ? EditorTool.pen : previousTool
        tool = target
    }

    /// Eraser on (remembering your tool) or back to that tool.
    private func flipEraser() {
        if tool == .eraser {
            let back = toolBeforeSqueeze ?? (previousTool == .eraser ? .pen : previousTool)
            tool = back == .eraser ? .pen : back
            toolBeforeSqueeze = nil
        } else {
            toolBeforeSqueeze = tool
            tool = .eraser
        }
        announce(tool)
    }

    func toggleEraser() {
        if tool == .eraser {
            tool = previousTool == .eraser ? .pen : previousTool
        } else {
            tool = .eraser
        }
    }

    func handleDoubleTap() {
        defer { if doubleTapAction != .colors && doubleTapAction != .off { announce(tool) } }
        switch doubleTapAction {
        case .previousTool:
            switchToPrevious()
        case .eraser:
            toggleEraser()
        case .colors:
            settingsRequest = true
        case .off:
            break
        case .system:
            switch UIPencilInteraction.preferredTapAction {
            case .switchEraser: toggleEraser()
            case .switchPrevious: switchToPrevious()
            case .showColorPalette, .showInkAttributes: settingsRequest = true
            default: break
            }
        }
    }

    /// A squeeze is one gesture, however long it lasts, and – as Apple recommends – it acts when
    /// you let go:
    /// - Toggle Eraser: every squeeze flips between the eraser and the tool you were using
    /// - Hold to Erase: the eraser only while you hold the squeeze
    /// If the release never arrives (or you keep squeezing), the squeeze still counts after 1 s,
    /// and the late release is then ignored – so each squeeze always acts exactly once.
    func handleSqueeze(_ phase: PencilSqueezePhase) {
        switch squeezeAction {
        case .toggleEraser, .previousTool, .colors:
            switch phase {
            case .began:
                squeezeDown = true
                squeezeDoneEarly = false
                squeezeFallback?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.squeezeDown else { return }
                    self.squeezeDown = false
                    self.squeezeDoneEarly = true
                    self.performSqueeze()
                }
                squeezeFallback = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
            case .ended:
                squeezeFallback?.cancel()
                squeezeDown = false
                if squeezeDoneEarly {
                    squeezeDoneEarly = false
                } else {
                    performSqueeze()
                }
            case .cancelled:
                squeezeFallback?.cancel()
                squeezeDown = false
                squeezeDoneEarly = false
            }
        case .holdToErase:
            switch phase {
            case .began:
                if tool != .eraser {
                    toolBeforeSqueeze = tool
                    tool = .eraser
                    announce(.eraser)
                }
            case .ended, .cancelled:
                if let restore = toolBeforeSqueeze {
                    tool = restore
                    toolBeforeSqueeze = nil
                    announce(restore)
                }
            }
        case .off:
            break
        }
    }

    private func performSqueeze() {
        switch squeezeAction {
        case .toggleEraser:
            flipEraser()
        case .previousTool:
            switchToPrevious()
            announce(tool)
        case .colors:
            settingsRequest = true
        case .holdToErase, .off:
            break
        }
    }
}
