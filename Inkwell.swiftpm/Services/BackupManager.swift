import Foundation
import UIKit

/// Keeps a copy of every note in a folder you choose (iCloud Drive is best), so your notes
/// survive deleting the app, a broken install, or moving to a new iPad.
///
/// - The backup is the folder "Inkwell Backup" inside the folder you pick.
/// - New and changed notes are copied when you close a note and when you leave the app.
/// - Nothing is ever removed from the backup automatically (only notes you delete yourself),
///   so an empty or broken library can never wipe it.
/// - Version history stays on the iPad (the backup holds each note as it is now).
final class BackupManager: ObservableObject {
    static let shared = BackupManager()
    static let folderName = "Inkwell Backup"

    @Published private(set) var folderName: String?
    @Published private(set) var lastBackup: Date?
    @Published private(set) var isWorking = false
    @Published var message: String?
    @Published var automatic: Bool {
        didSet { UserDefaults.standard.set(automatic, forKey: Keys.automatic) }
    }

    private enum Keys {
        static let bookmark = "Inkwell.Backup.bookmark"
        static let automatic = "Inkwell.Backup.automatic"
        static let last = "Inkwell.Backup.last"
    }

    private let queue = DispatchQueue(label: "inkwell.backup", qos: .utility)
    /// The library, reloaded after a restore.
    weak var library: NoteStore?

    private static var libraryRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inkwell", isDirectory: true)
    }

    init() {
        automatic = UserDefaults.standard.object(forKey: Keys.automatic) as? Bool ?? true
        lastBackup = UserDefaults.standard.object(forKey: Keys.last) as? Date
        folderName = resolveFolder()?.lastPathComponent
    }

    var isConfigured: Bool { folderName != nil }

    // MARK: Choosing the folder

    func chooseFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: Keys.bookmark)
            folderName = url.lastPathComponent
            backUp(force: true)
        } catch {
            message = "Couldn't use that folder: \(error.localizedDescription)"
        }
    }

    func forgetFolder() {
        UserDefaults.standard.removeObject(forKey: Keys.bookmark)
        folderName = nil
    }

    private func resolveFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Keys.bookmark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: Keys.bookmark)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    // MARK: Backing up

    /// Copies new and changed notes into the backup (in the background). `force` ignores the
    /// "automatically" switch (the Back Up Now button).
    func backUp(force: Bool = false) {
        guard force || automatic, !isWorking, let folder = resolveFolder() else { return }
        isWorking = true
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "Inkwell backup") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let source = Self.libraryRoot
        queue.async {
            let result = Self.mirror(from: source, into: folder)
            DispatchQueue.main.async {
                self.isWorking = false
                switch result {
                case .success:
                    let now = Date()
                    self.lastBackup = now
                    UserDefaults.standard.set(now, forKey: Keys.last)
                case .failure(let error):
                    if force { self.message = "Backup failed: \(error.localizedDescription)" }
                }
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            }
        }
    }

    /// A note you deleted leaves the backup too.
    func noteDeleted(_ id: UUID) {
        guard let folder = resolveFolder() else { return }
        queue.async {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let note = folder.appendingPathComponent(Self.folderName, isDirectory: true)
                .appendingPathComponent("Notes", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: note)
        }
    }

    private static let stampName = ".inkwell-backup-stamp"

    private static func mirror(from source: URL, into folder: URL) -> Result<Int, Error> {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let target = folder.appendingPathComponent(folderName, isDirectory: true)
        var copied = 0
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &coordinationError) { target in
            do {
                let notesTarget = target.appendingPathComponent("Notes", isDirectory: true)
                try fm.createDirectory(at: notesTarget, withIntermediateDirectories: true)
                for name in ["folders.json", "dividers.json"] {
                    let file = source.appendingPathComponent(name)
                    guard fm.fileExists(atPath: file.path) else { continue }
                    let destination = target.appendingPathComponent(name)
                    try? fm.removeItem(at: destination)
                    try fm.copyItem(at: file, to: destination)
                }
                let notes = (try? fm.contentsOfDirectory(at: source.appendingPathComponent("Notes", isDirectory: true),
                                                         includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for note in notes where note.hasDirectoryPath {
                    guard fm.fileExists(atPath: note.appendingPathComponent("note.json").path) else { continue }
                    let destination = notesTarget.appendingPathComponent(note.lastPathComponent, isDirectory: true)
                    let newest = newestChange(in: note)
                    if newest <= stamp(of: destination) { continue }
                    try copyNote(note, to: destination, stamp: newest)
                    copied += 1
                }
            } catch {
                failure = error
            }
        }
        if let error = failure ?? coordinationError { return .failure(error) }
        return .success(copied)
    }

    /// The newest file in a note (its version history aside).
    private static func newestChange(in note: URL) -> Double {
        var newest = 0.0
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: note, includingPropertiesForKeys: keys) else { return 0 }
        for case let url as URL in enumerator {
            if url.lastPathComponent == "versions" {
                enumerator.skipDescendants()
                continue
            }
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            newest = max(newest, date?.timeIntervalSinceReferenceDate ?? 0)
        }
        return newest
    }

    private static func stamp(of backup: URL) -> Double {
        guard let text = try? String(contentsOf: backup.appendingPathComponent(stampName)) else { return 0 }
        return Double(text) ?? 0
    }

    private static func copyNote(_ note: URL, to destination: URL, stamp: Double) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".copying-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for item in try fm.contentsOfDirectory(at: note, includingPropertiesForKeys: nil) where item.lastPathComponent != "versions" {
                try fm.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
            }
            try String(stamp).write(to: staging.appendingPathComponent(stampName), atomically: true, encoding: .utf8)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: Restoring

    /// Brings notes back from a backup: the "Inkwell Backup" folder (or the folder it's in, or an
    /// unzipped "Export Everything" archive). Notes you have already are only replaced by newer copies.
    func restore(from picked: URL) {
        isWorking = true
        let destination = Self.libraryRoot
        queue.async {
            let result = Self.restoreFiles(from: picked, into: destination)
            DispatchQueue.main.async {
                self.isWorking = false
                switch result {
                case .success(let count):
                    self.library?.reloadFromDisk()
                    self.message = count == 0
                        ? "Everything in that backup is already here."
                        : (count == 1 ? "Restored 1 note." : "Restored \(count) notes.")
                case .failure(let error):
                    self.message = error.localizedDescription
                }
            }
        }
    }

    private struct RestoreError: LocalizedError {
        var errorDescription: String? {
            "That folder doesn't contain an Inkwell backup. Choose the “Inkwell Backup” folder (or the folder it's in)."
        }
    }

    private static func restoreFiles(from picked: URL, into library: URL) -> Result<Int, Error> {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default

        let candidates = [picked, picked.appendingPathComponent(folderName), picked.appendingPathComponent("Inkwell")]
        guard let backup = candidates.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("Notes").path) }) else {
            return .failure(RestoreError())
        }

        var restored = 0
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: backup, options: [], error: &coordinationError) { backup in
            do {
                let notesTarget = library.appendingPathComponent("Notes", isDirectory: true)
                try fm.createDirectory(at: notesTarget, withIntermediateDirectories: true)
                let notes = (try? fm.contentsOfDirectory(at: backup.appendingPathComponent("Notes"), includingPropertiesForKeys: nil)) ?? []
                for note in notes where note.hasDirectoryPath && !note.lastPathComponent.hasPrefix(".") {
                    guard let saved = meta(at: note) else { continue }
                    let local = notesTarget.appendingPathComponent(note.lastPathComponent, isDirectory: true)
                    if let existing = meta(at: local), existing.modifiedAt >= saved.modifiedAt { continue }
                    let staging = notesTarget.appendingPathComponent(".restoring-\(UUID().uuidString)", isDirectory: true)
                    try fm.copyItem(at: note, to: staging)
                    try? fm.removeItem(at: staging.appendingPathComponent(stampName))
                    // Keep this iPad's version history of the note.
                    let versions = local.appendingPathComponent("versions", isDirectory: true)
                    if fm.fileExists(atPath: versions.path) {
                        try? fm.moveItem(at: versions, to: staging.appendingPathComponent("versions", isDirectory: true))
                    }
                    if fm.fileExists(atPath: local.path) { try fm.removeItem(at: local) }
                    try fm.moveItem(at: staging, to: local)
                    restored += 1
                }
                merge([Folder].self, file: "folders.json", from: backup, into: library)
                merge([SubjectDivider].self, file: "dividers.json", from: backup, into: library)
            } catch {
                failure = error
            }
        }
        if let error = failure ?? coordinationError { return .failure(error) }
        return .success(restored)
    }

    private static func meta(at note: URL) -> NoteMeta? {
        guard let data = try? Data(contentsOf: note.appendingPathComponent("note.json")) else { return nil }
        return try? NoteJSON.decoder.decode(NoteMeta.self, from: data)
    }

    /// Adds subjects / dividers from the backup that this iPad doesn't have.
    private static func merge<T: Codable & Identifiable>(_ type: [T].Type, file: String, from backup: URL, into library: URL) {
        guard let data = try? Data(contentsOf: backup.appendingPathComponent(file)),
              let saved = try? NoteJSON.decoder.decode([T].self, from: data) else { return }
        let localURL = library.appendingPathComponent(file)
        var local = (try? Data(contentsOf: localURL)).flatMap { try? NoteJSON.decoder.decode([T].self, from: $0) } ?? []
        let known = Set(local.map { "\($0.id)" })
        local.append(contentsOf: saved.filter { !known.contains("\($0.id)") })
        if let encoded = try? NoteJSON.encoder.encode(local) {
            try? encoded.write(to: localURL, options: .atomic)
        }
    }

    // MARK: Everything in one file

    /// A .zip of every note (without version history), for AirDrop, Files or a computer.
    func exportArchive(completion: @escaping (URL?) -> Void) {
        isWorking = true
        let source = Self.libraryRoot
        queue.async {
            let url = Self.makeArchive(of: source)
            DispatchQueue.main.async {
                self.isWorking = false
                completion(url)
            }
        }
    }

    private static func makeArchive(of source: URL) -> URL? {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("InkwellArchive-\(UUID().uuidString)", isDirectory: true)
        let staging = work.appendingPathComponent("Inkwell", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        do {
            let notesTarget = staging.appendingPathComponent("Notes", isDirectory: true)
            try fm.createDirectory(at: notesTarget, withIntermediateDirectories: true)
            for name in ["folders.json", "dividers.json"] {
                let file = source.appendingPathComponent(name)
                if fm.fileExists(atPath: file.path) { try fm.copyItem(at: file, to: staging.appendingPathComponent(name)) }
            }
            let notes = (try? fm.contentsOfDirectory(at: source.appendingPathComponent("Notes"), includingPropertiesForKeys: nil)) ?? []
            for note in notes where note.hasDirectoryPath {
                let target = notesTarget.appendingPathComponent(note.lastPathComponent, isDirectory: true)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for item in try fm.contentsOfDirectory(at: note, includingPropertiesForKeys: nil) where item.lastPathComponent != "versions" {
                    // Hard links: no extra space while the archive is made.
                    let destination = target.appendingPathComponent(item.lastPathComponent)
                    if (try? fm.linkItem(at: item, to: destination)) == nil {
                        try fm.copyItem(at: item, to: destination)
                    }
                }
            }
        } catch {
            return nil
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let output = fm.temporaryDirectory.appendingPathComponent("Inkwell Notes \(formatter.string(from: Date())).zip")
        var result: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &error) { zip in
            try? fm.removeItem(at: output)
            if (try? fm.copyItem(at: zip, to: output)) != nil { result = output }
        }
        return result
    }
}
