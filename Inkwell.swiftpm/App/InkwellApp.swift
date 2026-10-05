import SwiftUI

@main
struct InkwellApp: App {
    @StateObject private var store = NoteStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .tint(Theme.accent)
                // "Open in Inkwell" / share sheet (standalone build) – imports the file and opens it.
                .onOpenURL { url in
                    store.handleOpenURL(url)
                }
        }
    }
}
