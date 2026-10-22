import SwiftUI

/// Native reorder handles provide a precise alternative to dropping one subject above another.
struct SubjectOrderView: View {
    @ObservedObject var store: NoteStore
    let divider: SubjectDivider
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.folders(in: divider.id)) { subject in
                        Label {
                            Text(subject.name)
                        } icon: {
                            Image(systemName: "book.closed.fill")
                                .foregroundColor(Theme.folderColor(subject.colorIndex))
                        }
                        .frame(minHeight: 44)
                    }
                    .onMove { offsets, destination in
                        store.reorderFolders(in: divider.id, from: offsets, to: destination)
                    }
                } footer: { Text("Drag the handles to reorder subjects. Your order is saved automatically.") }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(divider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
