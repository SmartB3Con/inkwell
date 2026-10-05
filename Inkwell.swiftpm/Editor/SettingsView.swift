import SwiftUI

/// Apple Pencil & ink preferences (shared by the library and the editor).
struct InkSettingsView: View {
    @ObservedObject var tools: ToolState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Double-Tap", selection: $tools.doubleTapAction) {
                        ForEach(DoubleTapAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    Picker("Squeeze (Pencil Pro)", selection: $tools.squeezeAction) {
                        ForEach(SqueezeAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    Toggle("Draw with Finger", isOn: $tools.fingerDrawing)
                } header: {
                    Text("Apple Pencil")
                } footer: {
                    Text("With Draw with Finger off, the Pencil writes and one finger scrolls. With it on, scroll with two fingers.")
                }

                Section {
                    Toggle("Pressure Sensitivity", isOn: $tools.pressureSensitivity)
                    Toggle("Draw & Hold to Snap Shapes", isOn: $tools.shapeRecognition)
                    Toggle("Predictive Ink", isOn: $tools.predictiveInk)
                } header: {
                    Text("Ink")
                } footer: {
                    Text("Predictive ink draws slightly ahead of the Pencil to hide latency, but the tip of the line can move a little as it catches up. Leave it off for ink that never moves once it appears.")
                }

                Section {
                    Toggle("Auto-Add Pages", isOn: $tools.autoAddPages)
                    Toggle("Two-Finger Tap to Undo", isOn: $tools.undoGestures)
                } header: {
                    Text("Pages & Gestures")
                } footer: {
                    Text("Auto-Add Pages: writing on the last page adds a new blank page after it. A three-finger tap redoes.")
                }
            }
            .navigationTitle("Pencil & Ink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Settings opened from the library (no note open), with its own tool state.
struct LibrarySettingsSheet: View {
    @StateObject private var tools = ToolState()

    var body: some View {
        InkSettingsView(tools: tools)
    }
}
