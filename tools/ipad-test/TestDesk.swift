import SwiftUI

/// Simulator-only entry point with its own bundle identifier and synthetic notes.
@main
struct TestDesk: App {
    @StateObject private var store = TestDesk.seededStore()

    private static func seededStore() -> NoteStore {
        UserDefaults.standard.set(false, forKey: "Inkwell.showPages")
        let store = NoteStore()
        guard store.notes.isEmpty else { return store }
        let mechanics = store.addFolder(named: "Mechanics 2")?.id
        let physics = store.addFolder(named: "Physics")?.id
        let chemistry = store.addFolder(named: "Chemistry")?.id
        _ = store.createNote(title: "Rate equations", folderID: chemistry, style: .lined)
        _ = store.createNote(title: "Electric fields", folderID: physics, style: .grid)
        _ = store.createNote(title: "Centres of mass", folderID: mechanics, style: .dotted)
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            UIColor(red: 0.9, green: 0.94, blue: 1, alpha: 1).setFill()
            context.fill(bounds)
            ("Moments" as NSString).draw(at: CGPoint(x: 40, y: 72), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.systemIndigo
            ])
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 50, y: 360, width: 512, height: 6))
            let pivot = UIBezierPath()
            pivot.move(to: CGPoint(x: 306, y: 366))
            pivot.addLine(to: CGPoint(x: 276, y: 420))
            pivot.addLine(to: CGPoint(x: 336, y: 420))
            pivot.fill()
        }
        let origin = ImportOrigin(place: "Files", fileName: "WME02_01-June2024.jpg")
        _ = store.importImages([image], title: "Rigid bodies", folderID: mechanics, origin: origin)
        return store
    }

    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(store).tint(Theme.accent)
        }
    }
}
