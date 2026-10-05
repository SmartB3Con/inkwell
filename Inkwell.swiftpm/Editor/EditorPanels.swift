import SwiftUI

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
        HStack(spacing: 14) {
            ForEach(PaperStyle.allCases) { style in
                let selected = session.meta.paperStyle == style
                Button {
                    session.updatePaper(style: style, color: session.meta.paperColor, size: session.meta.pageSize, applyToExisting: true)
                } label: {
                    VStack(spacing: 5) {
                        PaperSwatch(style: style, color: session.meta.paperColor)
                            .frame(width: 40, height: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(selected ? Theme.accent : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                            )
                        Text(style.title)
                            .font(.caption2.weight(.medium))
                            .foregroundColor(selected ? Theme.accent : .primary)
                    }
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 50)

            Button(action: onImport) {
                VStack(spacing: 5) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 22))
                        .frame(width: 40, height: 52)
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
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide paper picker")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.15), radius: 14, y: 4)
        )
    }
}

// MARK: - Lasso selection bar

struct InkSelectionBar: View {
    @ObservedObject var session: NoteSession
    let info: InkSelectionInfo

    private static let colors = ["000000", "1F5FD6", "E0262B", "1E9E4A", "FF9500", "AF52DE"]

    var body: some View {
        HStack(spacing: 14) {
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
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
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
            }

            Button {
                withAnimation(.easeInOut(duration: 0.22)) { session.askChatGPT() }
            } label: {
                Label("Ask ChatGPT", systemImage: "bubble.left.and.text.bubble.right")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(red: 0.06, green: 0.64, blue: 0.5)))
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
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 3)
        )
    }
}

// MARK: - Text box / image inspector

struct ObjectInspector: View {
    @ObservedObject var session: NoteSession

    private static let textColors = ["000000", "1F5FD6", "E0262B", "1E9E4A", "FF9500"]

    var body: some View {
        if let object = session.selectedObject {
            HStack(spacing: 14) {
                if object.kind == .text {
                    Button {
                        session.updateSelectedObject { $0.fontSize = max(8, $0.fontSize - 2) }
                    } label: {
                        Image(systemName: "textformat.size.smaller")
                    }

                    Text("\(Int(object.fontSize))")
                        .font(.callout.monospacedDigit())
                        .frame(minWidth: 26)

                    Button {
                        session.updateSelectedObject { $0.fontSize = min(96, $0.fontSize + 2) }
                    } label: {
                        Image(systemName: "textformat.size.larger")
                    }

                    Divider().frame(height: 22)

                    ForEach(Self.textColors, id: \.self) { hex in
                        Button {
                            session.updateSelectedObject { $0.colorHex = hex }
                        } label: {
                            Circle()
                                .fill(Color(UIColor(hex: hex)))
                                .frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                        }
                    }

                    Divider().frame(height: 22)
                } else {
                    Text("Drag to move · corner dot to resize")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Button(role: .destructive) {
                    session.deleteSelectedObject()
                } label: {
                    Image(systemName: "trash")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(
                Capsule()
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 3)
            )
        }
    }
}

// MARK: - Zoom readout & page counter

struct ZoomHUD: View {
    let percent: Int

    var body: some View {
        Text("\(percent)%")
            .font(.system(size: 15, weight: .semibold).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.72)))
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
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(Color(.systemBackground))
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                )
        }
    }
}
