import SwiftUI
import UIKit

/// Apple Pencil & ink preferences (shared by the library and the editor).
struct InkSettingsView: View {
    @ObservedObject var tools: ToolState
    @Environment(\.dismiss) private var dismiss
    @State private var exportingApp = false
    @State private var exportedApp: ShareItem?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Squeeze (Pencil Pro)", value: "Duplicate or Erase")
                    LabeledContent("Double-Tap", value: "Switch Tool")
                    PencilTestRow()
                    Toggle("Draw with Finger", isOn: $tools.fingerDrawing)
                } header: {
                    Label("Apple Pencil", systemImage: "pencil.tip").foregroundColor(Theme.accent)
                } footer: {
                    Text("Squeeze to duplicate selected ink, then hover to position the copy. With no ink selected, hold to erase. Double-tap switches between your last two tools.\n\nWith Draw with Finger off, the Pencil writes and one finger scrolls. With it on, scroll with two fingers.")
                }

                Section {
                    Toggle("Pressure Sensitivity", isOn: $tools.pressureSensitivity)
                    Toggle("Draw & Hold to Snap Shapes", isOn: $tools.shapeRecognition)
                    Toggle("Align Lines & Shapes", isOn: $tools.shapeAlignment)
                    Toggle("Predictive Ink", isOn: $tools.predictiveInk)
                } header: {
                    Label("Ink", systemImage: "scribble").foregroundColor(Theme.accent)
                } footer: {
                    Text("Alignment joins nearby endpoints and shows guides as you move a shape. Turn it off for free angles and precise placement.\n\nPredictive ink draws slightly ahead of the Pencil to hide latency, but the tip of the line can move a little as it catches up. Leave it off for ink that never moves once it appears.")
                }

                Section {
                    Toggle("Auto-Add Pages", isOn: $tools.autoAddPages)
                    Toggle("Two-Finger Tap to Undo", isOn: $tools.undoGestures)
                } header: {
                    Label("Pages & Gestures", systemImage: "hand.draw").foregroundColor(Theme.accent)
                } footer: {
                    Text("Auto-Add Pages adds a blank page when you write on the last one. Tap with three fingers to redo.")
                }

                BackupSection()
                Section("PC connection") {
                    NavigationLink { PCConnectionView() } label: { Label("PC & Links", systemImage: "desktopcomputer") }
                }

                Section {
                    Button {
                        exportApp()
                    } label: {
                        HStack {
                            Label("Export Inkwell.ipa", systemImage: "app.badge")
                            Spacer()
                            if exportingApp { ProgressView() }
                        }
                    }
                    .disabled(exportingApp)
                } header: {
                    Label("App Export", systemImage: "square.and.arrow.up").foregroundColor(Theme.accent)
                } footer: {
                    Text("Packs this app into an .ipa file. Save it to Files (or AirDrop it to your PC), then install it with Sideloadly or AltStore using your Apple ID. The installed app gets its own home-screen icon and appears in other apps' share sheets. With a free Apple ID, re-install every 7 days – your notes are kept.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .font(Theme.TypeScale.body)
            .tint(Theme.accent)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $exportedApp) { item in
                ShareSheet(items: item.urls)
            }
            .alert(
                "Export failed",
                isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } }),
                presenting: exportError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
        }
    }

    private func exportApp() {
        exportingApp = true
        AppExporter.exportIPA { result in
            exportingApp = false
            switch result {
            case .success(let url):
                exportedApp = ShareItem(urls: [url])
            case .failure(let error):
                exportError = error.localizedDescription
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

/// Settings › Apple Pencil: squeeze or double-tap to check that Inkwell hears the Pencil.
struct PencilTestRow: View {
    @State private var heard: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: heard == nil ? "hand.tap" : "checkmark.circle.fill")
                .font(.title3)
                .foregroundColor(heard == nil ? .secondary : .green)
            VStack(alignment: .leading, spacing: 3) {
                Text(heard ?? "Test: squeeze or double-tap your Pencil now")
                    .foregroundColor(heard == nil ? .secondary : .primary)
                if let warning = Self.systemWarning {
                    Text(warning)
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(PencilProbe { heard = $0 })
    }

    /// iPadOS never passes a squeeze to apps when it's set to run a Shortcut.
    private static var systemWarning: String? {
        if #available(iOS 17.5, *), UIPencilInteraction.preferredSqueezeAction == .runSystemShortcut {
            return "Your iPad runs a Shortcut when you squeeze, so apps never hear it. In the Settings app › Apple Pencil › Squeeze, pick anything else."
        }
        return nil
    }
}

/// Listens for Pencil double-taps and squeezes on the window while the test row is showing.
private struct PencilProbe: UIViewRepresentable {
    let onEvent: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.interaction.delegate = context.coordinator
        context.coordinator.onEvent = onEvent
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        context.coordinator.onEvent = onEvent
    }

    final class ProbeView: UIView {
        let interaction = UIPencilInteraction()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            interaction.view?.removeInteraction(interaction)
            window?.addInteraction(interaction)
        }
    }

    final class Coordinator: NSObject, UIPencilInteractionDelegate {
        var onEvent: ((String) -> Void)?
        private var squeezeBegan: CFTimeInterval?

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            if #available(iOS 17.5, *) { return }
            onEvent?("Double-tap heard ✓")
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            onEvent?("Double-tap heard ✓")
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            let now = CACurrentMediaTime()
            switch squeeze.phase {
            case .began:
                squeezeBegan = now
                onEvent?("Squeezing…")
            case .ended:
                if let began = squeezeBegan {
                    onEvent?(String(format: "Squeeze heard ✓ (held %.1f s)", now - began))
                } else {
                    onEvent?("Squeeze heard ✓")
                }
                squeezeBegan = nil
            case .cancelled:
                squeezeBegan = nil
                onEvent?("Squeeze heard, then cancelled by iPadOS")
            default:
                break
            }
        }
    }
}
