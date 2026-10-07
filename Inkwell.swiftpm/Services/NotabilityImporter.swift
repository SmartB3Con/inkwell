import Foundation
import UIKit
import PDFKit

/// A note's files written into a scratch folder, ready to be moved into the library.
struct StagedNote {
    let paths: NotePaths
    let pages: [PageInfo]
    let objects: [PageObject]

    func discard() {
        try? FileManager.default.removeItem(at: paths.dir)
    }
}

enum NotabilityImporter {
    enum StageError: LocalizedError {
        case pdf

        var errorDescription: String? { "Couldn't build the note's pages." }
    }

    /// Writes base.pdf, the ink and the pictures of a Notability note. `pageIDs` are reused in
    /// order (a note imported again keeps its page ids, so time spent on each page stays).
    static func stage(_ note: NotabilityNote, reusing pageIDs: [UUID] = []) throws -> StagedNote {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("notability-\(UUID().uuidString)", isDirectory: true)
        let paths = NotePaths(dir: dir)
        paths.ensureDirectories()

        do {
            let document = PDFDocument()
            var papers: [String: PDFPage] = [:]
            var pages: [PageInfo] = []
            var objects: [PageObject] = []

            for (index, page) in note.pages.enumerated() {
                let id = index < pageIDs.count ? pageIDs[index] : UUID()
                if let source = page.pdfPage, let copy = source.copy() as? PDFPage {
                    document.insert(copy, at: document.pageCount)
                    pages.append(PageInfo(id: id, kind: .imported))
                } else {
                    let key = "\(page.size.width)x\(page.size.height)"
                    let paper = papers[key] ?? PaperRenderer.makePage(style: note.paperStyle, color: .white, size: page.size, spacing: note.paperSpacing)
                    papers[key] = paper
                    document.insert((paper.copy() as? PDFPage) ?? paper, at: document.pageCount)
                    pages.append(PageInfo(id: id, kind: .template))
                }

                if !page.strokes.isEmpty {
                    InkStorage.save(page.strokes, pageID: id, paths: paths)
                }
                for picture in page.images {
                    let objectID = UUID()
                    try picture.data.write(to: paths.image(objectID), options: .atomic)
                    objects.append(PageObject(id: objectID, pageID: id, kind: .image, frame: picture.frame,
                                              text: "", fontSize: 18, colorHex: "000000"))
                }
                for box in page.texts {
                    objects.append(PageObject(id: UUID(), pageID: id, kind: .text, frame: box.frame,
                                              text: box.text, fontSize: box.fontSize, colorHex: box.colorHex))
                }
            }

            guard document.pageCount == pages.count, let data = document.dataRepresentation() else { throw StageError.pdf }
            try data.write(to: paths.pdf, options: .atomic)
            return StagedNote(paths: paths, pages: pages, objects: objects)
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
}
