import SwiftUI
import PDFKit
import Combine
import UIKit

enum FormulaSheetStore {
    static let change = PassthroughSubject<Void, Never>()
    private static let identityKey = "Inkwell.formulaSheetIdentity"
    private static let positionKey = "Inkwell.formulaSheetPosition"

    struct ReadingPosition: Codable {
        var pageIndex: Int
        var point: CGPoint?
    }

    static var documentID: String {
        UserDefaults.standard.string(forKey: identityKey) ?? "existing-formula-sheet"
    }

    static func position(for id: String) -> ReadingPosition? {
        guard id == documentID, let data = UserDefaults.standard.data(forKey: positionKey) else { return nil }
        return try? JSONDecoder().decode(ReadingPosition.self, from: data)
    }

    static func remember(_ position: ReadingPosition, for id: String) {
        // A closing viewer for the previous file must not overwrite the new sheet's position.
        guard id == documentID, let data = try? JSONEncoder().encode(position) else { return }
        UserDefaults.standard.set(data, forKey: positionKey)
    }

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
        UserDefaults.standard.set(UUID().uuidString, forKey: identityKey)
        UserDefaults.standard.removeObject(forKey: positionKey)
    }
}

private final class FormulaPDFView: PDFView {
    private var sheetID: String?
    private var pendingPosition: FormulaSheetStore.ReadingPosition?
    private var restoring = false
    private var positionObservers = Set<AnyCancellable>()

    func show(_ pdf: PDFDocument, id: String) {
        guard document !== pdf || sheetID != id else { return }
        restoring = true
        sheetID = id
        pendingPosition = FormulaSheetStore.position(for: id) ?? .init(pageIndex: 0, point: nil)
        document = pdf
        autoScales = true
        restoring = false
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !restoring, let position = pendingPosition, let pdf = document,
              pdf.pageCount > 0, bounds.width > 0, bounds.height > 0 else { return }
        let index = min(max(position.pageIndex, 0), pdf.pageCount - 1)
        guard let page = pdf.page(at: index) else { return }
        // PDFKit needs the overlay's final bounds before navigating to the saved page.
        restoring = true
        pendingPosition = nil
        go(to: page)
        if index == position.pageIndex, let point = position.point,
           point.x.isFinite, point.y.isFinite {
            let box = page.bounds(for: displayBox)
            let destination = CGPoint(x: min(max(point.x, box.minX), box.maxX),
                                      y: min(max(point.y, box.minY), box.maxY))
            go(to: PDFDestination(page: page, at: destination))
        }
        restoring = false
    }

    func observePosition() {
        let center = NotificationCenter.default
        center.publisher(for: .PDFViewPageChanged, object: self)
            .sink { [weak self] _ in self?.rememberPosition() }
            .store(in: &positionObservers)
        center.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.rememberPosition() }
            .store(in: &positionObservers)
    }

    func stopObservingPosition() { positionObservers.removeAll() }

    func rememberPosition() {
        guard !restoring, pendingPosition == nil, bounds.width > 0, bounds.height > 0,
              let id = sheetID, let pdf = document, let page = currentPage else { return }
        let index = pdf.index(for: page)
        guard (0..<pdf.pageCount).contains(index) else { return }
        let destination = currentDestination
        let point = destination?.page === page ? destination?.point : nil
        let validPoint: CGPoint? = point.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        FormulaSheetStore.remember(.init(pageIndex: index, point: validPoint), for: id)
    }
}

private struct FormulaPDF: UIViewRepresentable {
    let document: PDFDocument
    let documentID: String
    func makeUIView(context: Context) -> FormulaPDFView {
        let view = FormulaPDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.secondarySystemBackground
        view.show(document, id: documentID)
        view.observePosition()
        return view
    }
    func updateUIView(_ view: FormulaPDFView, context: Context) {
        view.show(document, id: documentID)
    }
    static func dismantleUIView(_ view: FormulaPDFView, coordinator: Void) {
        view.rememberPosition()
        view.stopObservingPosition()
    }
}

struct FormulaSheetPanel: View {
    @Binding var widthFraction: Double
    let onClose: () -> Void
    let onChoose: () -> Void
    @State private var document: PDFDocument?
    @State private var documentID = FormulaSheetStore.documentID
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
            if let document { FormulaPDF(document: document, documentID: documentID) }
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
    private func load() {
        let id = FormulaSheetStore.documentID
        guard document == nil || documentID != id else { return }
        documentID = id
        document = PDFDocument(url: FormulaSheetStore.url)
    }
}
