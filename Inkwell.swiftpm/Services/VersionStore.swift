import UIKit
import PDFKit

struct NoteVersion: Identifiable, Hashable {
    let id: String
    let date: Date
    let url: URL
    let pageCount: Int
    let title: String
}

/// Version history. Each version is a folder in `versions/` with the same layout as the note
/// (note.json, base.pdf, ink/, images/). Files are hard-linked, so unchanged files take no
/// extra space; every save writes new files, so old versions never change.
enum VersionStore {
    private static let keepDays: Double = 30
    private static let maxVersions = 60

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter
    }()

    static func directory(_ paths: NotePaths) -> URL {
        paths.dir.appendingPathComponent("versions", isDirectory: true)
    }

    /// Call on the note's save queue (after pending writes).
    static func snapshot(paths: NotePaths) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.meta.path) else { return }
        let target = directory(paths).appendingPathComponent(stampFormatter.string(from: Date()), isDirectory: true)
        guard !fm.fileExists(atPath: target.path) else { return }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
        } catch {
            return
        }
        link(paths.meta, to: target.appendingPathComponent("note.json"))
        link(paths.pdf, to: target.appendingPathComponent("base.pdf"))
        for folder in ["ink", "images"] {
            let source = paths.dir.appendingPathComponent(folder, isDirectory: true)
            let destination = target.appendingPathComponent(folder, isDirectory: true)
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? [] {
                link(file, to: destination.appendingPathComponent(file.lastPathComponent))
            }
        }
        prune(paths)
    }

    private static func link(_ source: URL, to destination: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return }
        if (try? fm.linkItem(at: source, to: destination)) == nil {
            try? fm.copyItem(at: source, to: destination)
        }
    }

    static func list(paths: NotePaths) -> [NoteVersion] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: directory(paths), includingPropertiesForKeys: nil)) ?? []
        var versions: [NoteVersion] = []
        for folder in folders {
            guard let date = stampFormatter.date(from: folder.lastPathComponent) else { continue }
            var pages = 0
            var title = ""
            if let data = try? Data(contentsOf: folder.appendingPathComponent("note.json")),
               let meta = try? NoteJSON.decoder.decode(NoteMeta.self, from: data) {
                pages = meta.pages.count
                title = meta.title
            }
            versions.append(NoteVersion(id: folder.lastPathComponent, date: date, url: folder, pageCount: pages, title: title))
        }
        return versions.sorted { $0.date > $1.date }
    }

    private static func prune(_ paths: NotePaths) {
        let fm = FileManager.default
        let all = list(paths: paths)
        let cutoff = Date().addingTimeInterval(-keepDays * 24 * 3600)
        for (index, version) in all.enumerated() where index >= maxVersions || version.date < cutoff {
            try? fm.removeItem(at: version.url)
        }
    }

    /// Copies a version back over the note's files (time-on-page and replay history are kept).
    static func restore(_ version: NoteVersion, into paths: NotePaths) {
        let fm = FileManager.default
        for file in ["note.json", "base.pdf"] {
            let source = version.url.appendingPathComponent(file)
            let destination = paths.dir.appendingPathComponent(file)
            guard fm.fileExists(atPath: source.path) else { continue }
            let temporary = paths.dir.appendingPathComponent("restore-\(UUID().uuidString)")
            if (try? fm.copyItem(at: source, to: temporary)) != nil {
                if (try? fm.replaceItemAt(destination, withItemAt: temporary)) == nil {
                    try? fm.removeItem(at: destination)
                    try? fm.moveItem(at: temporary, to: destination)
                }
            }
        }
        for folder in ["ink", "images"] {
            let source = version.url.appendingPathComponent(folder, isDirectory: true)
            let destination = paths.dir.appendingPathComponent(folder, isDirectory: true)
            try? fm.removeItem(at: destination)
            if (try? fm.copyItem(at: source, to: destination)) == nil {
                try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            }
        }
    }

    static func thumbnail(of version: NoteVersion, width: CGFloat) -> UIImage? {
        let paths = NotePaths(dir: version.url)
        guard let data = try? Data(contentsOf: paths.meta),
              let meta = try? NoteJSON.decoder.decode(NoteMeta.self, from: data),
              let document = PDFDocument(url: paths.pdf),
              let page = document.page(at: 0),
              let first = meta.pages.first?.id else { return nil }
        let strokes = InkStorage.load(pageID: first, paths: paths)
        return NoteExporter.thumbnail(page: page, strokes: strokes, objects: meta.objects.filter { $0.pageID == first },
                                      paths: paths, width: width)
    }
}
