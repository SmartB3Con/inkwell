import SwiftUI

/// Popover shown when you tap the already-selected pen / pencil / highlighter / eraser.
struct ToolSettingsView: View {
    @ObservedObject var tools: ToolState
    let tool: EditorTool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(tool.title).font(Theme.TypeScale.heading)

            if tool == .eraser {
                eraserSection
            } else if let preset = tools.preset(for: tool) {
                InkPreview(
                    kind: inkKind,
                    style: tool == .pen ? preset.penStyle : .ballpoint,
                    width: preset.width,
                    color: UIColor(hex: preset.colorHex)
                )
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))

                if tool == .pen {
                    styleSection(preset)
                }
                ThicknessControl(tools: tools, tool: tool)
                ColourGrid(tools: tools, tool: tool)

                Toggle("Pressure sensitivity", isOn: $tools.pressureSensitivity)
                    .font(Theme.TypeScale.body)
                    .frame(minHeight: 44)
            }
        }
        .padding(20)
        .frame(maxWidth: 340)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private var inkKind: InkKind {
        switch tool {
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        default: return .pen
        }
    }

    // MARK: Pen style

    private func styleSection(_ preset: InkPreset) -> some View {
        HStack(spacing: 8) {
            ForEach(PenStyle.allCases) { style in
                Button {
                    tools.updatePreset(.pen) { $0.style = style.rawValue }
                } label: {
                    Text(style.title)
                        .font(Theme.TypeScale.label)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .foregroundColor(preset.penStyle == style ? Theme.accent : Color.primary)
                        .background(
                            Capsule().fill(preset.penStyle == style ? Theme.accent.opacity(0.15) : Theme.inset)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Eraser

    private var eraserSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Mode", selection: $tools.partialEraser) {
                Text("Partial").tag(true)
                Text("Whole Stroke").tag(false)
            }
            .pickerStyle(.segmented)

            Text(tools.partialEraser
                 ? "Erases only the ink you touch."
                 : "Removes every stroke you touch.")
                .font(.footnote)
                .foregroundColor(.secondary)

            Picker("Size", selection: $tools.eraserSizeIndex) {
                Text("Small").tag(0)
                Text("Medium").tag(1)
                Text("Large").tag(2)
            }
            .pickerStyle(.segmented)
        }
    }
}

/// The selected thickness of a pen, pencil or highlighter: a slider, fine steps and quick sizes.
struct ThicknessControl: View {
    @ObservedObject var tools: ToolState
    let tool: EditorTool

    private var quickSizes: [Float] {
        tool == .highlighter ? [6, 10, 14, 18, 24, 32] : [0.8, 1.2, 1.6, 2.2, 3, 4.2, 6, 9]
    }

    private var range: ClosedRange<Float> { tools.widthRange(for: tool) }
    private var step: Float { tool == .highlighter ? 1 : 0.1 }

    var body: some View {
        if let preset = tools.preset(for: tool) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Thickness").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(String(format: "%.1f pt", preset.width))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 10) {
                    stepButton("minus", to: preset.width - step)
                    Slider(
                        value: Binding(
                            get: { preset.width },
                            set: { tools.setWidth(($0 * 10).rounded() / 10, for: tool) }
                        ),
                        in: range
                    )
                    stepButton("plus", to: preset.width + step)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(quickSizes, id: \.self) { width in
                        quickSize(width, selected: abs(preset.width - width) < 0.05)
                    }
                }
            }
        }
    }

    private func quickSize(_ width: Float, selected: Bool) -> some View {
        let size = StyleTray.dotSize(width, range: range)
        return Button {
            tools.setWidth(width, for: tool)
        } label: {
            Circle()
                .fill(Color.primary.opacity(0.85))
                .frame(width: size, height: size)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .fill(selected ? Theme.accent.opacity(0.18) : Theme.inset)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: "%.1f points", width))
    }

    private func stepButton(_ symbol: String, to width: Float) -> some View {
        Button {
            tools.setWidth(min(max((width * 10).rounded() / 10, range.lowerBound), range.upperBound), for: tool)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.inset))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol == "plus" ? "Thicker" : "Thinner")
    }
}

/// Every colour plus a custom picker; picking one replaces the selected favourite colour.
struct ColourGrid: View {
    @ObservedObject var tools: ToolState
    let tool: EditorTool

    private var palette: [String] {
        tool == .highlighter ? ToolState.highlighterPalette : ToolState.penPalette
    }

    var body: some View {
        if let preset = tools.preset(for: tool) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Colour — replaces the selected favourite")
                    .font(.caption)
                    .foregroundColor(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 6), spacing: 8) {
                    ForEach(palette, id: \.self) { hex in
                        Button {
                            tools.setColor(hex: hex, for: tool)
                        } label: {
                            Circle()
                                .fill(Color(UIColor(hex: hex)))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                                .overlay(
                                    Circle()
                                        .strokeBorder(Theme.accent, lineWidth: 3)
                                        .padding(-4)
                                        .opacity(hex.uppercased() == preset.colorHex.uppercased() ? 1 : 0)
                                )
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                ColorPicker(
                    "Custom colour",
                    selection: Binding(
                        get: { Color(UIColor(hex: preset.colorHex)) },
                        set: { tools.setColor(hex: UIColor($0).hexString, for: tool) }
                    ),
                    supportsOpacity: false
                )
                .font(Theme.TypeScale.body)
                    .frame(minHeight: 44)
            }
        }
    }
}

/// A live sample stroke drawn with the real ink engine.
struct InkPreview: View {
    let kind: InkKind
    let style: PenStyle
    let width: Float
    let color: UIColor

    var body: some View {
        InkPreviewShape(kind: kind, style: style, width: width)
            .fill(Color(color.withAlphaComponent(kind.opacity)))
    }
}

struct InkPreviewShape: Shape {
    let kind: InkKind
    let style: PenStyle
    let width: Float

    func path(in rect: CGRect) -> Path {
        var points: [InkPoint] = []
        let steps = 80
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + 20 + (rect.width - 40) * t
            let y = rect.midY + sin(t * .pi * 2) * rect.height * 0.22
            let pressure = Float(0.3 + 0.55 * sin(t * .pi))
            points.append(InkPoint(CGPoint(x: x, y: y), pressure: pressure))
        }
        return Path(InkGeometry.path(points: points, kind: kind, style: style, width: width))
    }
}
