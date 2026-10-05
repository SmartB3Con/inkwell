import SwiftUI

enum ConversionMode {
    case text, math
}

struct ConversionRequest: Identifiable {
    let id = UUID()
    let pageID: UUID
    let mode: ConversionMode
    let bounds: CGRect
    let strokeIDs: Set<UUID>
    let color: UInt32
    let recognized: String
    /// True when `recognized` is LaTeX from the on-device maths model.
    var isLatex = false
}

/// Shows what was read from the handwriting (editable, since recognition isn't perfect).
struct ConversionSheet: View {
    @ObservedObject var session: NoteSession
    let request: ConversionRequest

    var body: some View {
        if request.mode == .math && request.isLatex {
            MathConversionView(session: session, request: request)
        } else {
            TextConversionView(session: session, request: request)
        }
    }
}

// MARK: - Maths (LaTeX)

struct MathConversionView: View {
    @ObservedObject var session: NoteSession
    let request: ConversionRequest

    @StateObject private var formula = MathRenderer()
    @StateObject private var answer = MathRenderer()
    @State private var latex: String
    @State private var analysis: LatexAnalysis
    @AppStorage("Inkwell.mathDegrees") private var degrees = false
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    init(session: NoteSession, request: ConversionRequest) {
        self.session = session
        self.request = request
        _latex = State(initialValue: request.recognized)
        _analysis = State(initialValue: LatexAnalysis(latex: request.recognized, answerLatex: nil, answerText: nil, note: nil))
    }

    private var inkHex: String { InkColor.hex(request.color) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    paperCard
                    editor
                    answerCard
                    actions
                }
                .padding(20)
            }
        }
        .background(Color(.systemGroupedBackground))
        .presentationDetents([.large])
        .onAppear(perform: refresh)
        .onChange(of: latex) { _ in refresh() }
        .onChange(of: degrees) { _ in refresh() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Handwriting → Maths")
                    .font(.system(size: 20, weight: .bold, design: .serif))
                Text("Read on your iPad · tap the LaTeX to fix anything")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(.systemBackground))
    }

    private var paperCard: some View {
        MathPreview(renderer: formula)
            .frame(height: 130)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            )
            .overlay(alignment: .topLeading) {
                Text("TYPESET")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1.5)
                    .foregroundColor(Theme.accent)
                    .padding(12)
            }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("LaTeX")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Picker("Angles", selection: $degrees) {
                    Text("Radians").tag(false)
                    Text("Degrees").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
            }
            TextField("LaTeX", text: $latex, axis: .vertical)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...6)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
    }

    @ViewBuilder
    private var answerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Answer", systemImage: "function")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
            if analysis.answerLatex != nil {
                MathPreview(renderer: answer)
                    .frame(height: 70)
                    .frame(maxWidth: .infinity)
                if let text = analysis.answerText {
                    Text(text)
                        .font(.callout.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            } else {
                Text(analysis.note ?? "Nothing to calculate – you can still insert it as typed maths.")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accent.opacity(0.10), Color.purple.opacity(0.06)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
    }

    private var actions: some View {
        VStack(spacing: 10) {
            actionButton("Replace with Typed Maths", symbol: "wand.and.stars", prominent: true) {
                insertFormula(replaceInk: true)
            }
            HStack(spacing: 10) {
                actionButton("Add Typed, Keep Ink", symbol: "plus.square.on.square") {
                    insertFormula(replaceInk: false)
                }
                if analysis.answerLatex != nil {
                    actionButton("Write Answer", symbol: "equal.square") {
                        insertAnswer()
                    }
                }
            }
            actionButton("Copy LaTeX", symbol: "doc.on.doc") {
                UIPasteboard.general.string = latex
                dismiss()
            }
        }
        .disabled(working || latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func actionButton(_ title: String, symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .foregroundColor(prominent ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(prominent ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Color(red: 0.42, green: 0.32, blue: 0.95)],
                                                                         startPoint: .leading, endPoint: .trailing))
                                        : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
                )
        }
        .buttonStyle(.plain)
    }

    private func refresh() {
        MathEngine.degrees = degrees
        analysis = LatexMath.analyze(latex)
        formula.render(latex, fontSize: 34, colorHex: "111111")
        if let answerLatex = analysis.answerLatex {
            answer.render(answerLatex, fontSize: 26, colorHex: "1F5FD6")
        }
    }

    private func insertFormula(replaceInk: Bool) {
        working = true
        // Re-render in the ink's colour for the page, using the visible preview's web view.
        formula.render(latex, fontSize: 34, colorHex: inkHex)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            formula.snapshot { image, size in
                working = false
                guard let image = image else { return }
                session.insertTypedMath(request, latex: latex, image: image, renderedSize: size, replaceInk: replaceInk, placeRight: false)
                dismiss()
            }
        }
    }

    private func insertAnswer() {
        guard let answerLatex = analysis.answerLatex else { return }
        working = true
        answer.render(answerLatex, fontSize: 26, colorHex: inkHex)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            answer.snapshot { image, size in
                working = false
                guard let image = image else { return }
                session.insertTypedMath(request, latex: answerLatex, image: image, renderedSize: size, replaceInk: false, placeRight: true)
                dismiss()
            }
        }
    }
}

// MARK: - Text (and maths fallback when the model isn't available)

struct TextConversionView: View {
    @ObservedObject var session: NoteSession
    let request: ConversionRequest

    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(session: NoteSession, request: ConversionRequest) {
        self.session = session
        self.request = request
        _text = State(initialValue: request.recognized)
    }

    private var analysis: MathAnalysis? {
        request.mode == .math ? MathEngine.analyze(text) : nil
    }

    private var replacementText: String {
        analysis?.replacement ?? text
    }

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Recognised text", text: $text, axis: .vertical)
                        .font(request.mode == .math ? .system(.title3, design: .monospaced) : .body)
                        .lineLimit(1...8)
                } header: {
                    Text(request.recognized.isEmpty ? "Nothing recognised – type it here" : "Recognised – tap to fix any mistakes")
                }

                if let analysis = analysis {
                    Section("Maths") {
                        Text(analysis.display.isEmpty ? " " : analysis.display)
                            .font(.title2)
                        if let answer = analysis.answer {
                            Label(answer, systemImage: "equal.circle.fill")
                                .font(.title2.weight(.semibold))
                                .foregroundColor(Theme.accent)
                        }
                        if let note = analysis.note {
                            Text(note)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section {
                    if let line = analysis?.answerLine {
                        Button {
                            session.insertConversionAnswer(request, answer: line)
                            dismiss()
                        } label: {
                            Label("Write Answer Next to It", systemImage: "equal.square")
                        }
                    }
                    Button {
                        session.finishConversion(request, text: replacementText, replaceInk: true)
                        dismiss()
                    } label: {
                        Label("Replace Handwriting with Text", systemImage: "character.textbox")
                    }
                    Button {
                        session.finishConversion(request, text: replacementText, replaceInk: false)
                        dismiss()
                    } label: {
                        Label("Add Text, Keep Handwriting", systemImage: "plus.square.on.square")
                    }
                    Button {
                        UIPasteboard.general.string = replacementText
                        dismiss()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                .disabled(isEmpty)
            }
            .navigationTitle(request.mode == .math ? "Convert to Maths" : "Convert to Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
