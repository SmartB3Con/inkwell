import SwiftUI

/// Notability-style pages sidebar on the right: numbered mini pages, scrollable,
/// follows the page you're on. Tap to jump, long-press for page actions.
struct PagesSidebar: View {
    @ObservedObject var session: NoteSession
    @ObservedObject var chrome: EditorChrome
    let onClose: () -> Void
    @State private var pendingDelete: Int?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text("Pages")
                    .font(Theme.TypeScale.noteTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("\(chrome.pageCount)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Theme.inset))
                }
                .accessibilityLabel("Hide pages")
            }
            .padding(.horizontal, 12)
            .frame(height: 46)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(Array(session.meta.pages.enumerated()), id: \.element.id) { index, info in
                            PageThumbnailCell(
                                session: session,
                                thumbs: session.thumbs,
                                isCurrent: chrome.currentPageIndex == index,
                                index: index,
                                pageID: info.id,
                                onDelete: { pendingDelete = index }
                            )
                            .id(info.id)
                        }

                        Button {
                            session.addPage(after: session.meta.pages.count - 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 70)
                                .background(
                                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                                        .strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                )
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .accessibilityLabel("Add page")
                    }
                    .padding(12)
                }
                .onAppear {
                    scroll(proxy, to: chrome.currentPageIndex, animated: false)
                }
                .onChange(of: chrome.currentPageIndex) { newIndex in
                    scroll(proxy, to: newIndex, animated: true)
                }
            }
        }
        .frame(width: 144)
        .background(Theme.paper)
        .confirmationDialog(
            "Delete this page?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Page", role: .destructive) {
                if let index = pendingDelete { session.deletePage(at: index) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Ink, text and images on the page are removed too.")
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        guard index >= 0, index < session.meta.pages.count else { return }
        let id = session.meta.pages[index].id
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }
}

struct PageThumbnailCell: View {
    let session: NoteSession
    @ObservedObject var thumbs: ThumbnailStore
    let isCurrent: Bool
    let index: Int
    let pageID: UUID
    let onDelete: () -> Void

    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 5) {
            Button {
                session.goTo(page: index)
            } label: {
                thumbnail
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isCurrent ? Theme.accent : Color.primary.opacity(0.12), lineWidth: isCurrent ? 3 : 1)
                    )
                    .shadow(color: Theme.shadow, radius: 6, y: 2)
            }
            .buttonStyle(.plain)

            HStack(spacing: 4) {
                Text("\(index + 1)")
                    .font(.caption.weight(isCurrent ? .bold : .regular))
                    .foregroundColor(isCurrent ? Theme.accent : Color.secondary)
                PageTimeLabel(activity: session.activity, pageID: pageID)
                Spacer(minLength: 0)
                Button {
                    session.replay(pageIndex: index)
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 17))
                        .foregroundColor(Theme.accent.opacity(0.85))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Replay page \(index + 1)")
            }
        }
        .task(id: thumbs.revision(pageID)) {
            let rendered: UIImage? = await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    thumbs.render(pageID: pageID, width: 120, session: session) { continuation.resume(returning: $0) }
                }
            }
            await MainActor.run { image = rendered }
        }
        .contextMenu {
            Button { session.addPage(after: index) } label: {
                Label("Insert Page After", systemImage: "plus.square")
            }
            Button { session.duplicatePage(at: index) } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }
            Button { session.movePage(at: index, by: -1) } label: {
                Label("Move Up", systemImage: "arrow.up")
            }
            .disabled(index == 0)
            Button { session.movePage(at: index, by: 1) } label: {
                Label("Move Down", systemImage: "arrow.down")
            }
            .disabled(index >= session.meta.pages.count - 1)

            Divider()

            Button { session.replay(pageIndex: index) } label: {
                Label("Replay Page", systemImage: "play.rectangle")
            }

            Divider()

            Button(role: .destructive) { session.clearPage(at: index) } label: {
                Label("Clear Page", systemImage: "eraser")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete Page", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image = image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else {
            Color.white.aspectRatio(0.77, contentMode: .fit)
        }
    }
}


/// "12m" under a page thumbnail – time spent studying that page.
struct PageTimeLabel: View {
    @ObservedObject var activity: ActivityStore
    let pageID: UUID

    var body: some View {
        let seconds = activity.seconds(for: pageID)
        if seconds >= 1 {
            Text(ActivityStore.short(seconds))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundColor(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Theme.inset))
        }
    }
}
