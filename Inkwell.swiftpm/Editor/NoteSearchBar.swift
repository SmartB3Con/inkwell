import SwiftUI

/// Find inside the open note: handwriting, typed text and imported PDF text.
final class NoteSearch: ObservableObject {
    struct Match: Identifiable, Equatable {
        let id: Int
        let pageIndex: Int
        let pageID: UUID
        /// Where on the page, in page points.
        let rect: CGRect
        let snippet: String
        let source: SearchSource

        static func == (lhs: Match, rhs: Match) -> Bool {
            lhs.id == rhs.id && lhs.pageID == rhs.pageID && lhs.rect == rhs.rect
        }
    }

    @Published var isActive = false
    @Published var query = ""
    @Published var matches: [Match] = []
    /// The match you're on, or nil before you've moved to one.
    @Published var current: Int?
    /// Handwriting is still being read in the background.
    @Published var isReading = false
}

/// Shows the search bar under the toolbox while searching.
struct NoteSearchOverlay: View {
    let session: NoteSession
    @ObservedObject var search: NoteSearch

    var body: some View {
        if search.isActive {
            NoteSearchBar(
                search: search,
                onSubmit: { session.nextSearchMatch() },
                onPrevious: { session.previousSearchMatch() },
                onNext: { session.nextSearchMatch() },
                onSelect: { session.goToSearchMatch($0) },
                onClose: { withAnimation(.easeInOut(duration: 0.2)) { session.closeSearch() } }
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct NoteSearchBar: View {
    @ObservedObject var search: NoteSearch
    let onSubmit: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    @FocusState private var focused: Bool

    /// One row per line of text, so a word found three times on a line shows once.
    private var rows: [NoteSearch.Match] {
        var seen = Set<String>()
        return search.matches.filter { seen.insert("\($0.pageIndex)|\($0.snippet)").inserted }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.secondary)
                TextField("Search handwriting, text and PDFs", text: $search.query)
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .focused($focused)
                    .onSubmit(onSubmit)
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)

                if search.isReading {
                    ProgressView()
                        .scaleEffect(0.75)
                        .accessibilityLabel("Reading handwriting")
                }

                if !search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(countText)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundColor(.secondary)
                        .fixedSize()
                }

                HStack(spacing: 2) {
                    arrow("chevron.up", label: "Previous match", action: onPrevious)
                    arrow("chevron.down", label: "Next match", action: onNext)
                }
                .disabled(search.matches.isEmpty)

                Button(action: onClose) {
                    Text("Done")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.accent)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)

            if focused && !rows.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { match in
                            Button {
                                focused = false
                                onSelect(match.id)
                            } label: {
                                resultRow(match)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 230)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.16), radius: 14, y: 4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .onAppear {
            if search.query.isEmpty { focused = true }
        }
    }

    private var countText: String {
        if search.matches.isEmpty { return search.isReading ? "Reading…" : "No results" }
        if let current = search.current { return "\(current + 1) of \(search.matches.count)" }
        return search.matches.count == 1 ? "1 result" : "\(search.matches.count) results"
    }

    private func arrow(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func resultRow(_ match: NoteSearch.Match) -> some View {
        HStack(spacing: 10) {
            Text("\(match.pageIndex + 1)")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(match.snippet)
                    .font(.system(size: 14))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Label(match.source.label, systemImage: match.source.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
