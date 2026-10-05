import SwiftUI

/// Notability-style confirmation that drops in from the top ("Imported … into Inkwell").
struct BannerView: View {
    @ObservedObject var store: NoteStore

    var body: some View {
        Group {
            if let message = store.banner {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.white, Theme.accent)
                    Text(message)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                }
                .padding(.leading, 12)
                .padding(.trailing, 18)
                .padding(.vertical, 11)
                .background(
                    Capsule()
                        .fill(Color(red: 0.11, green: 0.12, blue: 0.16).opacity(0.94))
                        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                )
                .onTapGesture { store.banner = nil }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.banner)
    }
}
