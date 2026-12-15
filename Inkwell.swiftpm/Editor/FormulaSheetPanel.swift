import SwiftUI
import PDFKit
import Combine

enum FormulaSheetStore {
    static let change = PassthroughSubject<Void, Never>()
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inkwell", isDirectory: true).appendingPathComponent("formula-sheet.pdf")
    }
    static func save(_ source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0, !pdf.isLocked else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

private struct FormulaPDF: UIViewRepresentable {
    let document: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.secondarySystemBackground
        view.document = document
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document; view.autoScales = true }
    }
}

struct FormulaSheetPanel: View {
    @Binding var widthFraction: Double
    let onClose: () -> Void
    let onChoose: () -> Void
    @State private var document: PDFDocument?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Formula sheet", systemImage: "function").font(.headline)
                Spacer()
                Button(document == nil ? "Choose PDF" : "Change", action: onChoose)
                Button(action: onClose) { Image(systemName: "xmark") }.accessibilityLabel("Close formula sheet")
            }.padding(12)
            HStack {
                Image(systemName: "rectangle.compress.horizontal")
                Slider(value: $widthFraction, in: 0.3...0.8).accessibilityLabel("Formula sheet width")
                Image(systemName: "rectangle.expand.horizontal")
            }.font(.caption).padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            if let document { FormulaPDF(document: document) }
            else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass").font(.largeTitle).foregroundColor(Theme.accent)
                    Text("Choose your formula sheet PDF").font(.headline)
                    Button("Choose PDF", action: onChoose).buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: Theme.shadow, radius: 16, y: 6)
        .onAppear(perform: load)
        .onReceive(FormulaSheetStore.change) { _ in load() }
    }
    private func load() { document = PDFDocument(url: FormulaSheetStore.url) }
}
