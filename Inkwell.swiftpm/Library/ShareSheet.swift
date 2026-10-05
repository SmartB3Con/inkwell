import SwiftUI

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The system share sheet (AirDrop, Files, Messages, Mail, Print, other note apps…).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
