import SwiftUI

@MainActor
struct PCConnectionView: View {
    @ObservedObject private var bridge = PCBridge.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var address = PCBridge.shared.address
    @State private var code = ""
    var onConnected: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if bridge.isPaired {
                        Label("Paired with your PC", systemImage: "desktopcomputer")
                        Text(bridge.address).font(.caption).foregroundColor(.secondary)
                        Button("Disconnect PC", role: .destructive) { bridge.disconnect() }
                    } else {
                        Text("Open Inkwell on PC on your computer, then click Pair iPad.")
                        TextField("PC address shown on computer", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Pairing code", text: $code)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        Button("Connect to PC") {
                            Task { if await bridge.pair(address: address, code: code) { onConnected?() } }
                        }.disabled(bridge.isPairing || code.isEmpty || address.isEmpty)
                        if bridge.isPairing { ProgressView("Connecting…") }
                    }
                    if let failure = bridge.failure { Text(failure).font(.footnote).foregroundColor(.secondary) }
                } header: { Text("Your PC") } footer: {
                    Text("Both devices must be on the same Wi-Fi. Use Send to PC in a note to send its pages, handwriting and images. Keep the PC program open to receive notes and links.")
                }
                Section {
                    if bridge.links.isEmpty { Text("Paste a web link into the PC program to see it here.").foregroundColor(.secondary) }
                    ForEach(bridge.links) { link in
                        if let destination = link.destination {
                            Link(destination: destination) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(destination.host ?? "Open link", systemImage: "link")
                                    Text(link.url).font(.caption).foregroundColor(.secondary).lineLimit(3)
                                }
                            }
                        }
                    }
                    if bridge.isPaired {
                        Button("Refresh links") { Task { await bridge.refreshLinks() } }
                            .disabled(bridge.isRefreshing)
                    }
                } header: { Text("Links from PC") } footer: {
                    Text("Links refresh while this screen is open. Received links are also kept for offline viewing.")
                }
            }
            .navigationTitle("PC & Links")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await bridge.refreshLinks() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await bridge.refreshLinks()
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                }
            }
        }
    }
}
