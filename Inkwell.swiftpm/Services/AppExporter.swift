import Foundation

/// Packs the running app into an installable `Inkwell.ipa`, straight from Swift Playgrounds
/// (technique by Riley Testut, the AltStore developer). Install the file with Sideloadly or AltStore.
///
/// While copying, it also adds the Info.plist keys that make "Inkwell" appear in other apps'
/// share sheets and show its folder in the Files app. Sideloading re-signs the app anyway,
/// so editing the copy is fine.
enum AppExporter {
    enum ExportError: LocalizedError {
        case zipFailed

        var errorDescription: String? {
            "Couldn't package the app. Try running it again from Swift Playgrounds first."
        }
    }

    /// Calls back on the main thread.
    static func exportIPA(completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try buildIPA() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func buildIPA() throws -> URL {
        let fm = FileManager.default
        let appURL = Bundle.main.bundleURL
        let work = fm.temporaryDirectory.appendingPathComponent("IPAExport-\(UUID().uuidString)", isDirectory: true)
        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        try fm.createDirectory(at: payload, withIntermediateDirectories: true)

        let copiedApp = payload.appendingPathComponent(appURL.lastPathComponent, isDirectory: true)
        try fm.copyItem(at: appURL, to: copiedApp)
        try patchInfoPlist(in: copiedApp)

        // Asking to read a folder "for uploading" makes the system hand us a zip of it.
        let output = work.appendingPathComponent("Inkwell.ipa")
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: payload, options: [.forUploading], error: &coordinatorError) { zipURL in
            do {
                try fm.copyItem(at: zipURL, to: output)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
        guard fm.fileExists(atPath: output.path) else { throw ExportError.zipFailed }
        return output
    }

    private static func patchInfoPlist(in app: URL) throws {
        let plistURL = app.appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: plistURL)
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var info = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any] else {
            return
        }

        // Apple doesn't allow "swift-playgrounds-" inside App IDs.
        if let identifier = info["CFBundleIdentifier"] as? String {
            info["CFBundleIdentifier"] = identifier.replacingOccurrences(of: "swift-playgrounds-", with: "")
        }
        info["CFBundleDisplayName"] = "Inkwell"
        info["UIFileSharingEnabled"] = true
        info["LSSupportsOpeningDocumentsInPlace"] = false
        info["CFBundleDocumentTypes"] = [
            [
                "CFBundleTypeName": "PDF Document",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["com.adobe.pdf"]
            ],
            [
                "CFBundleTypeName": "Image",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["public.image"]
            ],
            [
                "CFBundleTypeName": "Inkwell Note",
                "CFBundleTypeRole": "Editor",
                "LSHandlerRank": "Owner",
                "LSItemContentTypes": ["com.inkwellnotes.note"]
            ],
            [
                "CFBundleTypeName": "Notability Note",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["com.gingerlabs.notability.note", "com.gingerlabs.notability.ntb"]
            ],
            [
                "CFBundleTypeName": "Word Document",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"]
            ]
        ]
        info["UTExportedTypeDeclarations"] = [
            [
                "UTTypeIdentifier": "com.inkwellnotes.note",
                "UTTypeDescription": "Inkwell Note",
                "UTTypeConformsTo": ["public.data", "public.content"],
                "UTTypeTagSpecification": ["public.filename-extension": ["inkwell"]]
            ]
        ]
        info["UTImportedTypeDeclarations"] = [
            [
                "UTTypeIdentifier": "com.gingerlabs.notability.note",
                "UTTypeDescription": "Notability Note",
                "UTTypeConformsTo": ["public.data", "public.content"],
                "UTTypeTagSpecification": ["public.filename-extension": ["note"]]
            ],
            [
                "UTTypeIdentifier": "com.gingerlabs.notability.ntb",
                "UTTypeDescription": "Notability Note (.ntb)",
                "UTTypeConformsTo": ["public.data", "public.content"],
                "UTTypeTagSpecification": ["public.filename-extension": ["ntb"]]
            ]
        ]

        let patched = try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
        try patched.write(to: plistURL, options: .atomic)
    }
}
