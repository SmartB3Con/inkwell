import SwiftUI
import UIKit

enum Theme {
    /// Indigo ink on cool neutral surfaces. Paper previews keep their actual colour.
    static let uiAccent = adaptive(
        UIColor(red: 0.28, green: 0.30, blue: 0.82, alpha: 1),
        UIColor(red: 0.68, green: 0.73, blue: 1, alpha: 1)
    )
    static let accent = Color(uiAccent)
    static let action = Color(red: 0.28, green: 0.30, blue: 0.82)
    static let ink = Color(red: 0.12, green: 0.15, blue: 0.29)
    static let paper = Color(adaptive(
        UIColor(red: 0.952, green: 0.960, blue: 0.985, alpha: 1),
        UIColor(red: 0.062, green: 0.073, blue: 0.115, alpha: 1)
    ))
    static let surface = Color(adaptive(
        UIColor(red: 1, green: 1, blue: 1, alpha: 1),
        UIColor(red: 0.111, green: 0.132, blue: 0.196, alpha: 1)
    ))
    static let inset = Color(adaptive(
        UIColor(red: 0.895, green: 0.914, blue: 0.963, alpha: 1),
        UIColor(red: 0.18, green: 0.20, blue: 0.255, alpha: 1)
    ))
    static let border = Color(adaptive(
        UIColor(red: 0.19, green: 0.21, blue: 0.29, alpha: 0.12),
        UIColor(white: 1, alpha: 0.12)
    ))
    static let shadow = Color(adaptive(
        UIColor(red: 0.082, green: 0.116, blue: 0.30, alpha: 0.085),
        UIColor(white: 0, alpha: 0.28)
    ))
    static let success = Color(adaptive(
        UIColor(red: 0.18, green: 0.43, blue: 0.35, alpha: 1),
        UIColor(red: 0.48, green: 0.77, blue: 0.64, alpha: 1)
    ))
    static let warmAccent = Color(adaptive(
        UIColor(red: 0.65, green: 0.36, blue: 0.12, alpha: 1),
        UIColor(red: 0.94, green: 0.68, blue: 0.39, alpha: 1)
    ))

    enum TypeScale {
        static let title = Font.system(.largeTitle, design: .rounded).weight(.bold)
        static let heading = Font.system(.title3, design: .rounded).weight(.semibold)
        static let noteTitle = Font.system(.headline, design: .rounded).weight(.semibold)
        static let body = Font.system(.subheadline)
        static let label = Font.system(.subheadline).weight(.semibold)
        static let caption = Font.system(.caption).weight(.medium)
        static let metric = Font.system(.title2, design: .rounded).weight(.semibold).monospacedDigit()
    }

    static let controlRadius: CGFloat = 12
    static let surfaceRadius: CGFloat = 20
    static let quickAnimation = Animation.easeInOut(duration: 0.18)

    /// The desk around the pages also follows the system appearance.
    static let canvasBackground = adaptive(
        UIColor(red: 0.895, green: 0.914, blue: 0.963, alpha: 1),
        UIColor(red: 0.062, green: 0.073, blue: 0.115, alpha: 1)
    )

    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    static let folderColors: [Color] = [
        subjectColor(0.25, 0.35, 0.69, dark: (0.58, 0.69, 0.96)),
        subjectColor(0.67, 0.35, 0.14, dark: (0.94, 0.65, 0.40)),
        subjectColor(0.20, 0.45, 0.33, dark: (0.48, 0.76, 0.60)),
        subjectColor(0.70, 0.28, 0.43, dark: (0.93, 0.57, 0.70)),
        subjectColor(0.49, 0.34, 0.66, dark: (0.75, 0.64, 0.93)),
        subjectColor(0.16, 0.44, 0.49, dark: (0.43, 0.74, 0.79)),
        subjectColor(0.69, 0.29, 0.25, dark: (0.94, 0.58, 0.51)),
        subjectColor(0.53, 0.42, 0.12, dark: (0.88, 0.77, 0.43))
    ]

    private static func subjectColor(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(adaptive(
            UIColor(red: red, green: green, blue: blue, alpha: 1),
            UIColor(red: dark.0, green: dark.1, blue: dark.2, alpha: 1)
        ))
    }

    static let folderColorNames = ["Blue", "Orange", "Green", "Pink", "Purple", "Teal", "Red", "Yellow"]

    static func folderColor(_ index: Int) -> Color {
        folderColors[abs(index) % folderColors.count]
    }
}

/// Library colours for the sidebar, paper and primary actions.
enum LibraryPalette {
    static let paper = Theme.paper
    static let chip = Theme.inset
    static let card = Theme.surface
    static let sidebar = LinearGradient(
        colors: [Theme.ink, Color(red: 0.075, green: 0.096, blue: 0.19), Color(red: 0.063, green: 0.076, blue: 0.14)],
        startPoint: .top,
        endPoint: .bottom
    )
    static let ink = LinearGradient(
        colors: [Color(red: 0.24, green: 0.37, blue: 0.88), Theme.action, Color(red: 0.415, green: 0.265, blue: 0.81)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Buttons that sink slightly while pressed.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(reduceMotion ? nil : Theme.quickAnimation, value: configuration.isPressed)
    }
}

/// Shared paper surface for floating chrome, cards and inspectors.
private struct InkwellSurface: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            .shadow(color: Theme.shadow, radius: 2, y: 1)
            .shadow(color: Theme.shadow, radius: 14, y: 5)
    }
}

extension View {
    func inkwellSurface(radius: CGFloat = Theme.surfaceRadius) -> some View {
        modifier(InkwellSurface(radius: radius))
    }
}

/// Formatting buttons share generous hit areas, including symbol-only controls.
struct ChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .fill(configuration.isPressed ? Theme.inset : Color.clear))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(Theme.quickAnimation, value: configuration.isPressed)
    }
}

/// A floating strip stays centred when it fits and scrolls at narrow Split View widths.
struct ChromeStrip<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content.fixedSize(horizontal: true, vertical: false).padding(12)
            ScrollView(.horizontal, showsIndicators: false) {
                content.fixedSize(horizontal: true, vertical: false).padding(12)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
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
