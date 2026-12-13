import SwiftUI
import UIKit

// MARK: - Paper settings

struct PaperSettingsView: View {
    @ObservedObject var session: NoteSession
    @Environment(\.dismiss) private var dismiss

    @State private var style: PaperStyle
    @State private var color: PaperColor
    @State private var size: PageSizePreset
    @State private var applyToExisting = true

    init(session: NoteSession) {
        self.session = session
        _style = State(initialValue: session.meta.paperStyle)
        _color = State(initialValue: session.meta.paperColor)
        _size = State(initialValue: session.meta.pageSize)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Paper type") {
                    HStack(spacing: 16) {
                        ForEach(PaperStyle.allCases) { option in
                            Button {
                                style = option
                            } label: {
                                VStack(spacing: 6) {
                                    PaperSwatch(style: option, color: color)
                                        .frame(width: 48, height: 62)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5)
                                                .stroke(style == option ? Theme.accent : Color.primary.opacity(0.15),
                                                        lineWidth: style == option ? 2.5 : 1)
                                        )
                                    Text(option.title)
                                        .font(.caption)
                                        .foregroundColor(style == option ? Theme.accent : .primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("Paper colour") {
                    Picker("Paper colour", selection: $color) {
                        ForEach(PaperColor.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("New page size") {
                    Picker("Size", selection: $size) {
                        ForEach(PageSizePreset.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }

                Section {
                    Toggle("Apply to existing pages", isOn: $applyToExisting)
                } footer: {
                    Text("Only pages Inkwell created are restyled. Pages from imported PDFs are never changed.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .tint(Theme.accent)
            .navigationTitle("Paper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        session.updatePaper(style: style, color: color, size: size, applyToExisting: applyToExisting)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A tiny drawing of a paper template.
struct PaperSwatch: View {
    let style: PaperStyle
    let color: PaperColor

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(color.uiColor)))
            switch style {
            case .blank:
                break
            case .lined:
                var y: CGFloat = 10
                while y < size.height - 3 {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(Color(red: 0.62, green: 0.74, blue: 0.92)), lineWidth: 0.8)
                    y += 6
                }
            case .grid:
                var grid = Path()
                var x: CGFloat = 5
                while x < size.width {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                    x += 5
                }
                var y: CGFloat = 5
                while y < size.height {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                    y += 5
                }
                context.stroke(grid, with: .color(Color(red: 0.78, green: 0.82, blue: 0.88)), lineWidth: 0.5)
            case .dotted:
                var y: CGFloat = 5
                while y < size.height {
                    var x: CGFloat = 5
                    while x < size.width {
                        context.fill(Path(ellipseIn: CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4)),
                                     with: .color(Color(red: 0.55, green: 0.6, blue: 0.68)))
                        x += 5
                    }
                    y += 5
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

// MARK: - New-note paper picker (bottom of a fresh note, like Notability)

struct PaperPickerBar: View {
    @ObservedObject var session: NoteSession
    let onImport: () -> Void

    var body: some View {
        ChromeStrip { picker }
    }

    private var picker: some View {
        HStack(spacing: 8) {
            ForEach(PaperStyle.allCases) { style in
                let selected = session.meta.paperStyle == style
                Button {
                    session.updatePaper(style: style, color: session.meta.paperColor, size: session.meta.pageSize, applyToExisting: true)
                } label: {
                    VStack(spacing: 5) {
                        PaperSwatch(style: style, color: session.meta.paperColor)
                            .frame(width: 44, height: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(selected ? Theme.accent : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                            )
                        Text(style.title)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(selected ? Theme.accent : .primary)
                    }
                    .frame(minWidth: 44)
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 50)

            Button(action: onImport) {
                VStack(spacing: 5) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 22))
                        .frame(width: 44, height: 52)
                    Text("Import")
                        .font(.caption2.weight(.medium))
                }
                .foregroundColor(.primary)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation { session.showPaperPicker = false }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide paper picker")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .inkwellSurface()
    }
}

// MARK: - Lasso selection bar

private struct AlignmentButton: View {
    @ObservedObject var tools: ToolState
    var body: some View {
        Button { tools.shapeAlignment.toggle() } label: {
            Label(tools.shapeAlignment ? "Align" : "Free", systemImage: "ruler")
                .font(Theme.TypeScale.label)
                .foregroundColor(tools.shapeAlignment ? Theme.accent : .secondary)
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(tools.shapeAlignment ? Theme.accent.opacity(0.10) : Theme.inset, in: Capsule())
        }
        .accessibilityLabel("Align lines and shapes")
        .accessibilityValue(tools.shapeAlignment ? "On" : "Off")
    }
}

struct InkSelectionBar: View {
    @ObservedObject var session: NoteSession
    let info: InkSelectionInfo

    private static let colors = ["000000", "1F5FD6", "E0262B", "1E9E4A", "FF9500", "AF52DE"]

    var body: some View {
        ChromeStrip { selectionControls }
    }

    private var selectionControls: some View {
        HStack(spacing: 4) {
            AlignmentButton(tools: session.tools)
            Text(info.count == 1 ? "1 stroke" : "\(info.count) strokes")
                .font(.callout.weight(.semibold))

            Divider().frame(height: 22)

            ForEach(Self.colors, id: \.self) { hex in
                Button {
                    session.recolorInkSelection(hex: hex)
                } label: {
                    Circle()
                        .fill(Color(UIColor(hex: hex)))
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 22)

            Menu {
                Button { session.convertInkSelection(.text) } label: {
                    Label("Convert to Text", systemImage: "character.textbox")
                }
                Button { session.convertInkSelection(.math) } label: {
                    Label("Convert to Maths", systemImage: "function")
                }
            } label: {
                Label("Convert", systemImage: "wand.and.stars")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.semibold))
                    .frame(minHeight: 44)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.22)) { session.askChatGPT() }
            } label: {
                Label("Ask ChatGPT", systemImage: "bubble.left.and.text.bubble.right")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.action))
            }
            .buttonStyle(.plain)

            Button { session.duplicateInkSelection() } label: {
                Image(systemName: "plus.square.on.square")
            }
            .accessibilityLabel("Duplicate")

            Button(role: .destructive) { session.deleteInkSelection() } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Delete")

            Button { session.clearInkSelection() } label: {
                Text("Done").fontWeight(.semibold)
            }
        }
        .buttonStyle(ChromeButtonStyle())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .inkwellSurface()
    }
}

// MARK: - Text box / image inspector

/// The text formatting bar, on the keyboard (just above it) while you type in a text box, so
/// it's always in reach.
final class TextFormatAccessory: UIInputView {
    private let host: UIHostingController<ObjectInspector>

    init(session: NoteSession) {
        host = UIHostingController(rootView: ObjectInspector(session: session))
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 72), inputViewStyle: .keyboard)
        allowsSelfSizing = false
        autoresizingMask = .flexibleWidth
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// The bar under a selected text box or picture. For text: font, size, bold / italic /
/// underline / strikethrough, alignment, bullets, colour, and the box's fill and border.
struct ObjectInspector: View {
    @ObservedObject var session: NoteSession
    @State private var showColours = false

    private struct Fill: Hashable {
        let name: String
        let hex: String?
    }

    private static let textColors = [
        "000000", "48484A", "8E8E93", "1F5FD6", "0A84FF", "30B0C7",
        "1E9E4A", "34C759", "FF9500", "E0262B", "FF2D78", "AF52DE"
    ]
    private static let fills = [
        Fill(name: "None", hex: nil), Fill(name: "Yellow", hex: "FFF4B8"), Fill(name: "Blue", hex: "DDEBFF"),
        Fill(name: "Green", hex: "DDF4E2"), Fill(name: "Pink", hex: "FFE1EC"), Fill(name: "Purple", hex: "EEE2FF"),
        Fill(name: "Grey", hex: "EEEEF0")
    ]
    private static let sizes: [CGFloat] = [10, 12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64, 72, 96]

    var body: some View {
        if let object = session.selectedObject {
            ChromeStrip { inspector(object) }
        }
    }

    private func inspector(_ object: PageObject) -> some View {
        HStack(spacing: 4) {
            if object.kind == .text {
                textControls(object, style: object.textStyle ?? TextBoxStyle())
                Divider().frame(height: 22)
            } else {
                Label(object.kind == .math ? "Maths" : "Image", systemImage: object.kind == .math ? "function" : "photo")
                    .font(Theme.TypeScale.label)
                Divider().frame(height: 22)
                Button { session.fitSelectedImage() } label: {
                    Label("Fit Page", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(Theme.TypeScale.label)
                }
                Divider().frame(height: 22)
            }

            Button(role: .destructive) {
                session.deleteSelectedObject()
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Delete")
            if object.hasImage {
                Button { session.selectObject(nil) } label: { Text("Done").fontWeight(.semibold) }
            }
        }
        .buttonStyle(ChromeButtonStyle())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .inkwellSurface()
    }

    @ViewBuilder
    private func textControls(_ object: PageObject, style: TextBoxStyle) -> some View {
        Menu {
            ForEach(TextBoxStyle.Family.allCases) { family in
                Button {
                    restyle { $0.family = family }
                } label: {
                    if family == style.family {
                        Label(family.title, systemImage: "checkmark")
                    } else {
                        Text(family.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(style.family.title)
                    .font(Font(style.family.base(size: 15) as CTFont))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .frame(minWidth: 92, minHeight: 44)
        }
        .accessibilityLabel("Font")

        HStack(spacing: 8) {
            Button {
                session.styleSelectedText { $0.fontSize = max(6, $0.fontSize - 1) }
            } label: {
                Image(systemName: "minus")
            }
            .accessibilityLabel("Smaller")
            Menu {
                ForEach(Self.sizes, id: \.self) { size in
                    Button("\(Int(size)) pt") { session.styleSelectedText { $0.fontSize = size } }
                }
            } label: {
                Text("\(Int(object.fontSize.rounded()))")
                    .font(.callout.monospacedDigit())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Text size")
            Button {
                session.styleSelectedText { $0.fontSize = min(144, $0.fontSize + 1) }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Bigger")
        }

        Divider().frame(height: 22)

        HStack(spacing: 4) {
            emphasis("bold", "Bold", on: style.bold) { $0.bold.toggle() }
            emphasis("italic", "Italic", on: style.italic) { $0.italic.toggle() }
            emphasis("underline", "Underline", on: style.underline) { $0.underline.toggle() }
            emphasis("strikethrough", "Strikethrough", on: style.strikethrough) { $0.strikethrough.toggle() }
        }

        Button {
            restyle { $0.alignment = $0.alignment.next }
        } label: {
            Image(systemName: style.alignment.symbol)
        }
        .accessibilityLabel("Alignment")

        Button {
            session.updateSelectedObject { $0.text = TextBoxStyle.toggleBullets($0.text) }
        } label: {
            Image(systemName: "list.bullet")
        }
        .accessibilityLabel("Bullets")

        Divider().frame(height: 22)

        Button {
            showColours = true
        } label: {
            Circle()
                .fill(Color(UIColor(hex: object.colorHex)))
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Text colour")
        .popover(isPresented: $showColours) {
            colourPicker(object)
        }

        Menu {
            ForEach(Self.fills, id: \.self) { fill in
                Button {
                    restyle { $0.fillHex = fill.hex }
                } label: {
                    if fill.hex == style.fillHex {
                        Label(fill.name, systemImage: "checkmark")
                    } else {
                        Text(fill.name)
                    }
                }
            }
            Divider()
            Button {
                restyle { $0.borderHex = $0.borderHex == nil ? object.colorHex : nil }
            } label: {
                Label(style.borderHex == nil ? "Add Border" : "Remove Border", systemImage: "square.dashed")
            }
        } label: {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(style.fillHex.map { Color(UIColor(hex: $0)) } ?? Color.clear)
                .frame(width: 22, height: 22)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(style.borderHex.map { Color(UIColor(hex: $0)) } ?? Color.primary.opacity(0.35),
                                      style: StrokeStyle(lineWidth: 1.5, dash: style.borderHex == nil ? [3, 2] : []))
                )
        }
        .frame(width: 44, height: 44)
        .accessibilityLabel("Fill and border")
    }

    private func emphasis(_ symbol: String, _ name: String, on: Bool, _ change: @escaping (inout TextBoxStyle) -> Void) -> some View {
        Button {
            restyle(change)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: on ? .bold : .regular))
                .frame(width: 44, height: 44)
                .foregroundColor(on ? Theme.accent : Color.primary)
                .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(on ? Theme.accent.opacity(0.15) : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func restyle(_ change: (inout TextBoxStyle) -> Void) {
        session.styleSelectedText { object in
            var style = object.textStyle ?? TextBoxStyle()
            change(&style)
            object.textStyle = style
        }
    }

    private func colourPicker(_ object: PageObject) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Text Colour").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 6), spacing: 8) {
                ForEach(Self.textColors, id: \.self) { hex in
                    Button {
                        session.styleSelectedText { $0.colorHex = hex }
                    } label: {
                        Circle()
                            .fill(Color(UIColor(hex: hex)))
                            .frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                            .overlay(
                                Circle()
                                    .strokeBorder(Theme.accent, lineWidth: 3)
                                    .padding(-4)
                                    .opacity(hex.uppercased() == object.colorHex.uppercased() ? 1 : 0)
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
                    get: { Color(UIColor(hex: object.colorHex)) },
                    set: { colour in session.styleSelectedText { $0.colorHex = UIColor(colour).hexString } }
                ),
                supportsOpacity: false
            )
            .font(Theme.TypeScale.body)
            .frame(minHeight: 44)
        }
        .padding(20)
        .frame(maxWidth: 320)
        .background(Theme.surface)
    }
}

// MARK: - Zoom readout & page counter

struct ZoomHUD: View {
    let percent: Int

    var body: some View {
        Text("\(percent)%")
            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Capsule().fill(Theme.ink.opacity(0.94)))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
    }
}

struct PageCounter: View {
    let session: NoteSession
    @ObservedObject var chrome: EditorChrome

    var body: some View {
        Menu {
            Button("First Page") { session.goTo(page: 0) }
            Button("Previous Page") { session.goTo(page: max(0, chrome.currentPageIndex - 1)) }
            Button("Next Page") { session.goTo(page: min(chrome.pageCount - 1, chrome.currentPageIndex + 1)) }
            Button("Last Page") { session.goTo(page: chrome.pageCount - 1) }
            Divider()
            Button("Fit Width (100%)") { session.zoom(.fitWidth) }
            Button("Fit Page") { session.zoom(.fitPage) }
        } label: {
            Text("\(chrome.currentPageIndex + 1) / \(chrome.pageCount)")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundColor(.primary)
                .padding(.horizontal, 14)
                .frame(minWidth: 64, minHeight: 44)
                .inkwellSurface(radius: Theme.controlRadius)
        }
    }
}
