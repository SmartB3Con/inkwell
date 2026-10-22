import SwiftUI
import PDFKit

/// Fast-changing editor values (undo state, page number, zoom). Kept separate from `NoteSession`
/// so that finishing a stroke only refreshes the few views that show these, not the whole editor.
final class EditorChrome: ObservableObject {
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var currentPageIndex = 0
    @Published var pageCount = 1
    @Published var zoomPercent = 100
    @Published var showZoomHUD = false
}

/// Page thumbnails for the sidebar. The page itself (PDF + images) is rendered once on the main
/// thread and cached; ink is composited on top on a background queue, so writing never stutters.
final class ThumbnailStore: ObservableObject {
    @Published private(set) var revisions: [UUID: Int] = [:]

    private let queue = DispatchQueue(label: "inkwell.thumbnails", qos: .utility)
    private let cache = NSCache<NSString, UIImage>()
    private let backgrounds = NSCache<NSString, UIImage>()
    private var backgroundRevisions: [UUID: Int] = [:]

    init() {
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        backgrounds.totalCostLimit = 16 * 1024 * 1024
        backgrounds.countLimit = 24
    }

    private static func cost(_ image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
    }

    func revision(_ id: UUID) -> Int {
        revisions[id] ?? 0
    }

    /// Ink on these pages changed.
    func inkChanged(_ ids: Set<UUID>) {
        for id in ids { revisions[id, default: 0] += 1 }
    }

    /// The page background (paper, PDF, images, text boxes) changed.
    func pageChanged(_ id: UUID) {
        backgroundRevisions[id, default: 0] += 1
        revisions[id, default: 0] += 1
    }

    /// Must be called on the main thread; `completion` is always called exactly once, on main.
    func render(pageID: UUID, width: CGFloat, session: NoteSession, completion: @escaping (UIImage?) -> Void) {
        let key = "\(pageID.uuidString)-\(revision(pageID))-\(Int(width))" as NSString
        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }
        guard let inputs = session.thumbnailInputs(pageID: pageID) else {
            completion(nil)
            return
        }

        let backgroundKey = "\(pageID.uuidString)-\(backgroundRevisions[pageID] ?? 0)-\(Int(width))" as NSString
        let background: UIImage
        if let existing = backgrounds.object(forKey: backgroundKey) {
            background = existing
        } else {
            background = NoteExporter.thumbnail(
                page: inputs.page,
                strokes: [],
                objects: inputs.objects,
                paths: session.paths,
                width: width
            )
            backgrounds.setObject(background, forKey: backgroundKey, cost: Self.cost(background))
        }

        let strokes = inputs.strokes
        let scale = width / max(inputs.pageSize.width, 1)
        queue.async {
            let format = UIGraphicsImageRendererFormat()
            format.scale = background.scale
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: background.size, format: format).image { ctx in
                background.draw(at: .zero)
                ctx.cgContext.scaleBy(x: scale, y: scale)
                InkGeometry.draw(strokes, in: ctx.cgContext)
            }
            DispatchQueue.main.async {
                self.cache.setObject(image, forKey: key, cost: Self.cost(image))
                completion(image)
            }
        }
    }
}
