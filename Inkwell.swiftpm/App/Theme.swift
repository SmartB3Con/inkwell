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
