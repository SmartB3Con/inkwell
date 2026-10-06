/// Which build this is. The GitHub build writes the real commit and date over this file;
/// in Swift Playgrounds it says "dev".
enum BuildInfo {
    static let commit = "dev"
    static let date = ""

    static var label: String { date.isEmpty ? commit : "\(commit) · \(date)" }
}
