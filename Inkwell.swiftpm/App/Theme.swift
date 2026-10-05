import SwiftUI
import UIKit

enum Theme {
    /// Notability-style blue.
    static let uiAccent = UIColor(red: 0.13, green: 0.42, blue: 0.93, alpha: 1)
    static let accent = Color(uiAccent)

    /// The light grey "desk" around the pages.
    static let canvasBackground = UIColor(red: 0.925, green: 0.93, blue: 0.945, alpha: 1)

    static let folderColors: [Color] = [
        Color(red: 0.13, green: 0.42, blue: 0.93),
        Color(red: 0.96, green: 0.55, blue: 0.13),
        Color(red: 0.20, green: 0.70, blue: 0.40),
        Color(red: 0.91, green: 0.27, blue: 0.47),
        Color(red: 0.55, green: 0.36, blue: 0.86),
        Color(red: 0.12, green: 0.66, blue: 0.75),
        Color(red: 0.88, green: 0.24, blue: 0.20),
        Color(red: 0.95, green: 0.76, blue: 0.10)
    ]

    static let folderColorNames = ["Blue", "Orange", "Green", "Pink", "Purple", "Teal", "Red", "Yellow"]

    static func folderColor(_ index: Int) -> Color {
        folderColors[abs(index) % folderColors.count]
    }
}

/// Library colours: a dark "ink" sidebar next to a warm paper desk.
enum LibraryPalette {
    static let paper = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.08, blue: 0.10, alpha: 1)
            : UIColor(red: 0.965, green: 0.953, blue: 0.93, alpha: 1)
    })
    static let chip = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.08)
            : UIColor(red: 0.915, green: 0.9, blue: 0.87, alpha: 1)
    })
    static let card = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1)
            : UIColor.white
    })
    static let sidebar = LinearGradient(
        colors: [Color(red: 0.07, green: 0.08, blue: 0.115), Color(red: 0.11, green: 0.095, blue: 0.17)],
        startPoint: .top,
        endPoint: .bottom
    )
    static let ink = LinearGradient(
        colors: [Theme.accent, Color(red: 0.47, green: 0.33, blue: 0.96)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Buttons that sink slightly while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A little notebook: coloured cover, darker spine and a white label.
struct NotebookCover: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [color, color.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle()
                    .fill(Color.black.opacity(0.2))
                    .frame(width: width * 0.2)
                RoundedRectangle(cornerRadius: width * 0.04, style: .continuous)
                    .fill(Color.white.opacity(0.9))
                    .frame(width: width * 0.5, height: height * 0.13)
                    .offset(x: width * 0.34, y: height * 0.2)
            }
            .clipShape(RoundedRectangle(cornerRadius: width * 0.12, style: .continuous))
        }
    }
}
