import SwiftUI

@main
struct InkwellApp: App {
    // Start lifecycle/power observations on main before any background workers are created.
    private let energy = EnergyPolicy.shared
    @StateObject private var store = NoteStore()
    @Environment(\.scenePhase) private var scenePhase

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
        .onChange(of: scenePhase) { phase in
            // Leaving the app: copy new and changed notes to the backup folder.
            if phase == .background { BackupManager.shared.backUp() }
        }
    }
}
