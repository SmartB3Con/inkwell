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
                        .foregroundStyle(Color.white, Theme.action)
                    Text(message)
                        .font(Theme.TypeScale.label)
                        .foregroundColor(.white)
                        .lineLimit(2)
                }
                .padding(.leading, 12)
                .padding(.trailing, 18)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.surfaceRadius, style: .continuous)
                        .fill(Theme.ink.opacity(0.96))
                        .shadow(color: Theme.shadow, radius: 12, y: 4)
                )
                .onTapGesture { store.banner = nil }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.banner)
    }
}
