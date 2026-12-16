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
    /// What a long restore is doing ("Importing 3 of 40…").
    @Published private(set) var progress: String?
    @Published var automatic: Bool {
        didSet { UserDefaults.standard.set(automatic, forKey: Keys.automatic) }
    }

    private enum Keys {
        static let bookmark = "Inkwell.Backup.bookmark"
        static let automatic = "Inkwell.Backup.automatic"
        static let last = "Inkwell.Backup.last"
    }

    private let queue = DispatchQueue(label: "inkwell.backup", qos: .utility)
    private var pendingAutomatic = false
    private var energyObserver: NSObjectProtocol?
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
        _ = EnergyPolicy.shared
        energyObserver = NotificationCenter.default.addObserver(forName: EnergyPolicy.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.pendingAutomatic, EnergyPolicy.shared.snapshot.allowsAutomaticWork else { return }
            self.backUp()
        }
    }

    deinit {
        if let energyObserver = energyObserver { NotificationCenter.default.removeObserver(energyObserver) }
    }

    private final class Cancellation {
        private let lock = NSLock()
        private var cancelled = false
        private let respectsPower: Bool
        init(respectsPower: Bool) { self.respectsPower = respectsPower }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool {
            lock.lock()
            let expired = cancelled
            lock.unlock()
            return expired || (respectsPower && EnergyPolicy.shared.snapshot.reduceEffects)
        }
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
        if !force, EnergyPolicy.shared.snapshot.reduceEffects {
            pendingAutomatic = true
            return
        }
        pendingAutomatic = false
        isWorking = true
        let cancellation = Cancellation(respectsPower: !force)
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "Inkwell backup") {
            cancellation.cancel()
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        let source = Self.libraryRoot
        queue.async {
            let result = Self.mirror(from: source, into: folder, cancellation: cancellation)
            DispatchQueue.main.async {
                self.isWorking = false
                switch result {
                case .success:
                    let now = Date()
                    self.lastBackup = now
                    UserDefaults.standard.set(now, forKey: Keys.last)
                case .failure(let error):
                    if !force { self.pendingAutomatic = true }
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
            let legacy = folder.appendingPathComponent(Self.folderName, isDirectory: true)
                .appendingPathComponent(".legacy-notes", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
            try? FileManager.default.removeItem(at: legacy)
            let organized = folder.appendingPathComponent(Self.folderName, isDirectory: true)
                .appendingPathComponent(Self.organizedName, isDirectory: true)
            if let enumerator = FileManager.default.enumerator(at: organized, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator where file.lastPathComponent.hasSuffix(" - \(id.uuidString).inkwell") {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private static let stampName = ".inkwell-backup-stamp"

    private static let organizedName = "Library"

    private static func removeEmptyParents(from folder: URL, stoppingAt root: URL) {
        let fm = FileManager.default
        var current = folder.standardizedFileURL
        let boundary = root.standardizedFileURL
        while current != boundary && current.path.hasPrefix(boundary.path + "/") {
            guard let children = try? fm.contentsOfDirectory(atPath: current.path), children.isEmpty else { break }
            do { try fm.removeItem(at: current) } catch { break }
            current.deleteLastPathComponent()
        }
    }

    private static func component(_ name: String, id: UUID) -> String {
        backupName(name) + " - " + String(id.uuidString.prefix(8))
    }

    private static func backupName(_ name: String) -> String {
        let safe = String(NoteExporter.safeName(name).prefix(80))
        return safe.hasPrefix(".") ? "_" + safe : safe
    }

    private static func organizedFolder(for note: NoteMeta, folders: [Folder], dividers: [SubjectDivider], root: URL) -> URL {
        guard let folder = folders.first(where: { $0.id == note.folderID }) else {
            return root.appendingPathComponent("Unfiled", isDirectory: true)
        }
        var chain: [SubjectDivider] = []
        var parent = folder.dividerID
        var visited = Set<UUID>()
        while let id = parent, visited.insert(id).inserted,
              let divider = dividers.first(where: { $0.id == id }) {
            chain.append(divider)
            parent = divider.parentID
        }
        var result = root
        for divider in chain.reversed() {
            let duplicate = dividers.filter { $0.parentID == divider.parentID && backupName($0.name).localizedCaseInsensitiveCompare(backupName(divider.name)) == .orderedSame }.count > 1
            result.appendPathComponent(duplicate ? component(divider.name, id: divider.id) : backupName(divider.name), isDirectory: true)
        }
        let duplicate = folders.filter { $0.dividerID == folder.dividerID && backupName($0.name).localizedCaseInsensitiveCompare(backupName(folder.name)) == .orderedSame }.count > 1
        result.appendPathComponent(duplicate ? component(folder.name, id: folder.id) : backupName(folder.name), isDirectory: true)
        return result
    }

    private static func archiveData(for note: URL, cancellation: Cancellation) throws -> Data {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: note, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw CocoaError(.fileReadUnknown)
        }
        var files: [String: Data] = [:]
        for case let file as URL in enumerator {
            if cancellation.isCancelled { throw CocoaError(.userCancelled) }
            let relative = String(file.path.dropFirst(note.path.count + 1))
            if relative == "versions" { enumerator.skipDescendants(); continue }
            if (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[relative] = try Data(contentsOf: file)
            }
        }
        guard files["note.json"] != nil, files["base.pdf"] != nil else { throw InkwellError.invalid }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(InkwellArchive(version: 1, files: files))
    }

    private static func mirror(from source: URL, into folder: URL, cancellation: Cancellation) -> Result<Int, Error> {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let target = folder.appendingPathComponent(folderName, isDirectory: true)
        var copied = 0
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: [], error: &coordinationError) { target in
            do {
                let notesTarget = target.appendingPathComponent(organizedName, isDirectory: true)
                try fm.createDirectory(at: notesTarget, withIntermediateDirectories: true)
                for name in ["folders.json", "dividers.json"] {
                    if cancellation.isCancelled { throw CocoaError(.userCancelled) }
                    let file = source.appendingPathComponent(name)
                    guard fm.fileExists(atPath: file.path) else { continue }
                    let destination = target.appendingPathComponent(name)
                    if fm.contents(atPath: file.path) == fm.contents(atPath: destination.path) { continue }
                    try? fm.removeItem(at: destination)
                    try fm.copyItem(at: file, to: destination)
                }
                let folders = (try? Data(contentsOf: source.appendingPathComponent("folders.json"))).flatMap { try? NoteJSON.decoder.decode([Folder].self, from: $0) } ?? []
                let dividers = (try? Data(contentsOf: source.appendingPathComponent("dividers.json"))).flatMap { try? NoteJSON.decoder.decode([SubjectDivider].self, from: $0) } ?? []
                let notes = (try? fm.contentsOfDirectory(at: source.appendingPathComponent("Notes", isDirectory: true),
                                                         includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for note in notes where note.hasDirectoryPath {
                    if cancellation.isCancelled { throw CocoaError(.userCancelled) }
                    guard let metadata = meta(at: note) else { continue }
                    let module = organizedFolder(for: metadata, folders: folders, dividers: dividers, root: notesTarget)
                    try fm.createDirectory(at: module, withIntermediateDirectories: true)
                    let destination = module.appendingPathComponent(backupName(metadata.title) + " - " + metadata.id.uuidString + ".inkwell")
                    let newest = newestChange(in: note)
                    let previous = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSinceReferenceDate ?? 0
                    if newest <= previous { continue }
                    let data = try archiveData(for: note, cancellation: cancellation)
                    try data.write(to: destination, options: .atomic)
                    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: newest)], ofItemAtPath: destination.path)
                    if let enumerator = fm.enumerator(at: notesTarget, includingPropertiesForKeys: nil) {
                        for case let old as URL in enumerator where old != destination && old.lastPathComponent.hasSuffix(" - \(metadata.id.uuidString).inkwell") {
                            try fm.removeItem(at: old)
                            removeEmptyParents(from: old.deletingLastPathComponent(), stoppingAt: notesTarget)
                        }
                    }
                    copied += 1
                }
                let oldNotes = target.appendingPathComponent("Notes", isDirectory: true)
                let hiddenNotes = target.appendingPathComponent(".legacy-notes", isDirectory: true)
                if fm.fileExists(atPath: oldNotes.path) && !fm.fileExists(atPath: hiddenNotes.path) {
                    try fm.moveItem(at: oldNotes, to: hiddenNotes)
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
            // OCR is reconstructable; a refreshed search index alone doesn't require a backup.
            if url.lastPathComponent == "search.json" { continue }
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

    private static func copyNote(_ note: URL, to destination: URL, stamp: Double, cancellation: Cancellation) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".copying-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for item in try fm.contentsOfDirectory(at: note, includingPropertiesForKeys: nil) where item.lastPathComponent != "versions" {
                if cancellation.isCancelled { throw CocoaError(.userCancelled) }
                try fm.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
            }
            try String(stamp).write(to: staging.appendingPathComponent(stampName), atomically: true, encoding: .utf8)
            if cancellation.isCancelled { throw CocoaError(.userCancelled) }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    // MARK: Restoring

    /// Brings notes back from a folder you pick. It can hold an Inkwell backup (the "Inkwell
    /// Backup" folder, the folder it's in, or an unzipped "Export Everything" archive),
    /// Notability notes (a Notability backup from Dropbox, iCloud Drive…), or both. Notes you have
    /// already are only replaced by newer copies.
    func restore(from picked: URL) {
        isWorking = true
        progress = "Opening the folder…"
        let destination = Self.libraryRoot
        queue.async {
            let outcome = Self.restoreFiles(from: picked, into: destination)
            DispatchQueue.main.async {
                self.finishRestore(outcome, picked: picked)
            }
        }
    }

    private struct RestoreOutcome {
        var found = FolderSurvey()
        var restored = 0
        var libraryChanged = false
        var error: Error?
    }

    /// What's in a picked folder.
    private struct FolderSurvey {
        /// The folder holding Notes/ (an Inkwell backup).
        var backup: URL?
        /// Notability .note and .ntb files and PDFs (outside an Inkwell backup).
        var notabilityFiles = 0
        /// What's at the top of the folder, to say what was found when it isn't a backup.
        var contents: [String] = []
    }

    private func finishRestore(_ outcome: RestoreOutcome, picked: URL) {
        if outcome.restored > 0 || outcome.libraryChanged { library?.reloadFromDisk() }
        var parts: [String] = []
        if outcome.found.backup != nil {
            parts.append(outcome.restored == 0
                ? "Everything in your Inkwell backup is already here."
                : (outcome.restored == 1 ? "Restored 1 note from your Inkwell backup." : "Restored \(outcome.restored) notes from your Inkwell backup."))
        }
        if let error = outcome.error {
            parts.append("Something went wrong: \(error.localizedDescription)")
        }

        guard outcome.found.notabilityFiles > 0, let library = library else {
            if outcome.found.backup == nil && outcome.error == nil {
                parts.append(Self.nothingFound(outcome.found, folder: picked.lastPathComponent))
            }
            isWorking = false
            progress = nil
            message = parts.joined(separator: "\n\n")
            return
        }

        progress = "Looking for Notability notes…"
        let before = parts
        Task { @MainActor in
            let result = await library.importFolder(picked) { step, done, total in
                self.progress = total == 0 ? "Looking for Notability notes…" : "\(step) \(done) of \(total)…"
            }
            self.isWorking = false
            self.progress = nil
            self.message = (before + [Self.describe(result)]).joined(separator: "\n\n")
        }
    }

    private static func nothingFound(_ found: FolderSurvey, folder: String) -> String {
        var text = "There's no Inkwell backup and no Notability notes in “\(folder)”."
        if found.contents.isEmpty {
            text += " It looks empty. If it's in Dropbox, open it once in the Files app so it downloads, then try again."
        } else {
            text += " It has: " + found.contents.joined(separator: ", ") + "."
        }
        return text
    }

    private static func describe(_ result: NoteStore.FolderImportResult) -> String {
        var lines: [String] = []
        lines.append(result.notes == 1 ? "Brought over 1 Notability note." : "Brought over \(result.notes) Notability notes.")
        if result.updated > 0 {
            lines.append(result.updated == 1 ? "1 note had changed in Notability and was updated." : "\(result.updated) notes had changed in Notability and were updated.")
        }
        if result.alreadyHere > 0 {
            lines.append(result.alreadyHere == 1 ? "1 was already up to date." : "\(result.alreadyHere) were already up to date.")
        }
        if result.redated > 0 {
            lines.append(result.redated == 1 ? "Put right the date of 1 note." : "Put right the dates of \(result.redated) notes.")
        }
        if !result.leftOut.isEmpty {
            lines.append("Not brought over: " + result.leftOut.joined(separator: ", ") + ".")
        }
        if !result.failed.isEmpty {
            lines.append("Couldn't read: " + result.failed.prefix(8).joined(separator: ", ") + (result.failed.count > 8 ? "…" : "."))
        }
        return lines.joined(separator: " ")
    }

    private static func restoreFiles(from picked: URL, into library: URL) -> RestoreOutcome {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var outcome = RestoreOutcome()

        // A coordinated read of the folder makes Dropbox, iCloud Drive and other file providers
        // download what's in it (listing a folder they haven't fetched yet can come back empty).
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: picked, options: [], error: &coordinationError) { folder in
            outcome.found = survey(folder)
            guard let backup = outcome.found.backup else { return }
            do {
                let notesTarget = library.appendingPathComponent("Notes", isDirectory: true)
                try fm.createDirectory(at: notesTarget, withIntermediateDirectories: true)
                let notes = ["Notes", ".legacy-notes"].flatMap {
                    (try? fm.contentsOfDirectory(at: backup.appendingPathComponent($0), includingPropertiesForKeys: nil)) ?? []
                }
                for note in notes where note.hasDirectoryPath && !note.lastPathComponent.hasPrefix(".") {
                    guard let saved = meta(at: note) else { continue }
                    let local = notesTarget.appendingPathComponent(note.lastPathComponent, isDirectory: true)
                    if let existing = meta(at: local), existing.modifiedAt >= saved.modifiedAt { continue }
                    let staging = notesTarget.appendingPathComponent(".restoring-\(UUID().uuidString)", isDirectory: true)
                    try fm.copyItem(at: note, to: staging)
                    try? fm.removeItem(at: staging.appendingPathComponent(stampName))
                    try replaceRestoredNote(staging: staging, local: local)
                    outcome.restored += 1
                }
                let organized = backup.appendingPathComponent(organizedName, isDirectory: true)
                if let enumerator = fm.enumerator(at: organized, includingPropertiesForKeys: [.isRegularFileKey]) {
                    for case let file as URL in enumerator where file.pathExtension.lowercased() == "inkwell" {
                        let data = try Data(contentsOf: file)
                        let archive = try PropertyListDecoder().decode(InkwellArchive.self, from: data)
                        guard let metaData = archive.files["note.json"] else { throw InkwellError.invalid }
                        let saved = try NoteJSON.decoder.decode(NoteMeta.self, from: metaData)
                        let local = notesTarget.appendingPathComponent(saved.id.uuidString, isDirectory: true)
                        if let existing = meta(at: local), existing.modifiedAt >= saved.modifiedAt { continue }
                        let staging = notesTarget.appendingPathComponent(".restoring-\(UUID().uuidString)", isDirectory: true)
                        do {
                            _ = try InkwellCodec.importArchive(from: file, into: NotePaths(dir: staging))
                            try replaceRestoredNote(staging: staging, local: local)
                            outcome.restored += 1
                        } catch {
                            try? fm.removeItem(at: staging)
                            throw error
                        }
                    }
                }
                let foldersChanged = merge([Folder].self, file: "folders.json", from: backup, into: library)
                let dividersChanged = merge([SubjectDivider].self, file: "dividers.json", from: backup, into: library)
                outcome.libraryChanged = foldersChanged || dividersChanged
            } catch {
                outcome.error = error
            }
        }
        if outcome.error == nil, let error = coordinationError { outcome.error = error }
        return outcome
    }

    /// Looks for an Inkwell backup in the folder or up to two folders down, and counts the
    /// Notability notes in it.
    private static func survey(_ folder: URL) -> FolderSurvey {
        let fm = FileManager.default
        var found = FolderSurvey()
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        func isDirectory(_ url: URL) -> Bool {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        func isBackup(_ url: URL) -> Bool {
            let notes = url.appendingPathComponent("Notes", isDirectory: true)
            let organized = url.appendingPathComponent(organizedName, isDirectory: true)
            if isDirectory(organized) { return true }
            guard isDirectory(notes) else { return false }
            if fm.fileExists(atPath: url.appendingPathComponent("folders.json").path) { return true }
            return children(notes).contains { fm.fileExists(atPath: $0.appendingPathComponent("note.json").path) }
        }

        let top = children(folder)
        found.contents = top.prefix(8).map { $0.lastPathComponent } + (top.count > 8 ? ["…"] : [])
        if isBackup(folder) {
            found.backup = folder
        } else {
            let level1 = top.filter { isDirectory($0) }
            if let direct = level1.first(where: { isBackup($0) }) {
                found.backup = direct
            } else {
                for child in level1 {
                    if let nested = children(child).first(where: { isDirectory($0) && isBackup($0) }) {
                        found.backup = nested
                        break
                    }
                }
            }
        }

        // Notability notes anywhere, skipping Inkwell's own note folders.
        guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return found }
        for case let url as URL in enumerator {
            if url.lastPathComponent == organizedName, url.deletingLastPathComponent().standardizedFileURL == found.backup?.standardizedFileURL {
                enumerator.skipDescendants()
                continue
            }
            var name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
            } else if name.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            switch (name as NSString).pathExtension.lowercased() {
            case "note", "ntb":
                found.notabilityFiles += 1
                enumerator.skipDescendants()
            case "pdf":
                found.notabilityFiles += 1
            default:
                if isDirectory(url), fm.fileExists(atPath: url.appendingPathComponent("note.json").path) {
                    enumerator.skipDescendants()
                }
            }
        }
        return found
    }

    private static func meta(at note: URL) -> NoteMeta? {
        guard let data = try? Data(contentsOf: note.appendingPathComponent("note.json")) else { return nil }
        return try? NoteJSON.decoder.decode(NoteMeta.self, from: data)
    }

    private static func replaceRestoredNote(staging: URL, local: URL) throws {
        let fm = FileManager.default
        let versions = local.appendingPathComponent("versions", isDirectory: true)
        let stagedVersions = staging.appendingPathComponent("versions", isDirectory: true)
        if fm.fileExists(atPath: versions.path) {
            if fm.fileExists(atPath: stagedVersions.path) { try fm.removeItem(at: stagedVersions) }
            try fm.copyItem(at: versions, to: stagedVersions)
        }
        guard fm.fileExists(atPath: local.path) else {
            try fm.moveItem(at: staging, to: local)
            return
        }
        let original = local.deletingLastPathComponent().appendingPathComponent(".restore-original-\(UUID().uuidString)", isDirectory: true)
        try fm.moveItem(at: local, to: original)
        do {
            try fm.moveItem(at: staging, to: local)
        } catch {
            do { try fm.moveItem(at: original, to: local) }
            catch { throw error }
            throw error
        }
        try? fm.removeItem(at: original)
    }

    /// Adds subjects / dividers from the backup that this iPad doesn't have.
    @discardableResult
    private static func merge<T: Codable & Identifiable>(_ type: [T].Type, file: String, from backup: URL, into library: URL) -> Bool {
        guard let data = try? Data(contentsOf: backup.appendingPathComponent(file)),
              let saved = try? NoteJSON.decoder.decode([T].self, from: data) else { return false }
        let localURL = library.appendingPathComponent(file)
        var local = (try? Data(contentsOf: localURL)).flatMap { try? NoteJSON.decoder.decode([T].self, from: $0) } ?? []
        let known = Set(local.map { "\($0.id)" })
        let additions = saved.filter { !known.contains("\($0.id)") }
        guard !additions.isEmpty else { return false }
        local.append(contentsOf: additions)
        if let encoded = try? NoteJSON.encoder.encode(local) {
            do { try encoded.write(to: localURL, options: .atomic); return true } catch { return false }
        }
        return false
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
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try mirror(from: source, into: staging, cancellation: Cancellation(respectsPower: false)).get()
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
