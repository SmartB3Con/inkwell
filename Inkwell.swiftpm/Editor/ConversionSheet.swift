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
}

/// Shows what was read from the handwriting (editable, since recognition isn't perfect)
/// and, for maths, the calculated answer.
struct ConversionSheet: View {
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
