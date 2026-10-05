import Foundation

/// `.inkwell` is a single-file backup of a note (PDF base + ink + images + metadata).
/// It's a binary property list holding `[relativePath: Data]`, so it round-trips between devices.
struct InkwellArchive: Codable {
    var version: Int
    var files: [String: Data]
}

enum InkwellError: LocalizedError {
    case invalid

    var errorDescription: String? {
        "That file isn't a valid Inkwell note."
    }
}

enum InkwellCodec {

    static func export(meta: NoteMeta, paths: NotePaths) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: paths.dir.path) else { return nil }

        var files: [String: Data] = [:]
        for case let relative as String in enumerator {
            if relative == "thumb.jpg" { continue }
            let full = paths.dir.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: full.path, isDirectory: &isDirectory),
               !isDirectory.boolValue,
               let data = try? Data(contentsOf: full) {
                files[relative] = data
            }
        }

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(InkwellArchive(version: 1, files: files)) else { return nil }

        let url = NoteExporter.makeExportDirectory()
            .appendingPathComponent(NoteExporter.safeName(meta.title) + ".inkwell")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Unpacks an archive into `paths.dir` and returns the note metadata it contained.
    static func importArchive(from url: URL, into paths: NotePaths) throws -> NoteMeta {
        let data = try Data(contentsOf: url)
        let archive = try PropertyListDecoder().decode(InkwellArchive.self, from: data)
        guard let metaData = archive.files["note.json"], archive.files["base.pdf"] != nil else {
            throw InkwellError.invalid
        }

        paths.ensureDirectories()
        for (relative, bytes) in archive.files {
            let components = relative.split(separator: "/")
            guard !components.isEmpty, !components.contains(".."), !relative.hasPrefix("/") else { continue }
            let destination = paths.dir.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try bytes.write(to: destination)
        }
        return try NoteJSON.decoder.decode(NoteMeta.self, from: metaData)
    }
}
