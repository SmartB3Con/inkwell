import SwiftUI

/// Popover shown when you tap the already-selected pen / pencil / highlighter / eraser.
struct ToolSettingsView: View {
    @ObservedObject var tools: ToolState
    let tool: EditorTool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(tool.title).font(.headline)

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
                thicknessSection(preset)
                colorSection(preset)

                Toggle("Pressure sensitivity", isOn: $tools.pressureSensitivity)
                    .font(.subheadline)
            }
        }
        .padding(20)
        .frame(width: 340)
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
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundColor(preset.penStyle == style ? Theme.accent : Color.primary)
                        .background(
                            Capsule().fill(preset.penStyle == style ? Theme.accent.opacity(0.15) : Color(.secondarySystemFill))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Thickness

    private func thicknessSection(_ preset: InkPreset) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Thickness").font(.caption).foregroundColor(.secondary)
                Spacer()
                Text(String(format: "%.1f pt", preset.width))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Slider(
                value: Binding(
                    get: { preset.width },
                    set: { tools.setWidth($0, for: tool) }
                ),
                in: tools.widthRange(for: tool)
            )
        }
    }

    // MARK: Colours

    private func colorSection(_ preset: InkPreset) -> some View {
        let palette = tool == .highlighter ? ToolState.highlighterPalette : ToolState.penPalette
        return VStack(alignment: .leading, spacing: 10) {
            Text("Colour — replaces the selected favourite")
                .font(.caption)
                .foregroundColor(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                ForEach(palette, id: \.self) { hex in
                    Button {
                        tools.setColor(hex: hex, for: tool)
                    } label: {
                        Circle()
                            .fill(Color(UIColor(hex: hex)))
                            .frame(height: 32)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                            .overlay(
                                Circle()
                                    .strokeBorder(Theme.accent, lineWidth: 3)
                                    .padding(-4)
                                    .opacity(hex.uppercased() == preset.colorHex.uppercased() ? 1 : 0)
                            )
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
            .font(.subheadline)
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
