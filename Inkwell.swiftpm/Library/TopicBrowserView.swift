import SwiftUI
import SafariServices

struct ModuleTopicsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ModuleTopicCatalog
    @State private var newTopic = ""
    @State private var errorMessage: String?
    let onSave: (ModuleTopicCatalog) -> Void

    init(catalog: ModuleTopicCatalog?, subjectName: String, onSave: @escaping (ModuleTopicCatalog) -> Void) {
        _draft = State(initialValue: catalog ?? ModuleTopicCatalog(code: "", name: subjectName, syllabusURL: "", topics: []))
        self.onSave = onSave
    }
    var body: some View {
        Form {
            Section("Module") {
                TextField("Module code, e.g. WME02", text: $draft.code).textInputAutocapitalization(.characters).autocorrectionDisabled()
                TextField("Module name", text: $draft.name)
                TextField("Syllabus URL (optional)", text: $draft.syllabusURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Menu("Use Pearson Edexcel IAL specification") {
                    ForEach(SpecificationTopics.all, id: \.code) { catalog in
                        Button("\(catalog.name) · \(catalog.code)") { draft = catalog }
                    }
                }
                if let specification = draft.specification {
                    Text(specification).font(.caption).foregroundColor(.secondary)
                    if let url = URL(string: draft.syllabusURL) {
                        Link("Open specification", destination: url)
                    }
                }
            }
            Section {
                ForEach($draft.topics) { $topic in TextField("Topic name", text: $topic.name) }
                HStack {
                    TextField("Add a topic", text: $newTopic)
                    Button("Add") {
                        let name = newTopic.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !draft.topics.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return }
                        draft.topics.append(QuestionTopic(id: UUID().uuidString, name: name, keywords: [name]))
                        newTopic = ""
                    }.disabled(newTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: { Text("Topics") } footer: { Text("FP1–FP3, M2 and Physics/Chemistry Units 4–6 have supplied 2018 specification lists. A question can belong to several topics. Unsupported modules can use a draft list from Codex, which needs review.") }
            Button("Save Module & Topics") {
                do {
                    draft.code = draft.code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(try draft.validated(allowEmptyTopics: true)); dismiss()
                } catch { errorMessage = error.localizedDescription }
            }
        }
        .navigationTitle("Module & Topics")
        .alert("Check module topics", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
}

@MainActor
struct TopicClassifierSettingsView: View {
    @ObservedObject private var codex = NativeCodexClient.shared
    @State private var connection = TopicServerSettings.connection
    @AppStorage("topicCodexModel") private var model = ""
    @AppStorage("topicCodexFast") private var fast = false
    var body: some View {
        Form {
            Section {
                if codex.isConnecting { ProgressView("Connecting to Codex") }
                if NativeCodexClient.isAvailable {
                    Label(codex.isSignedIn ? codex.accountName : "Sign in with your ChatGPT account",
                          systemImage: codex.isSignedIn ? "checkmark.circle.fill" : "person.crop.circle")
                    if codex.isSignedIn {
                        Button("Sign Out", role: .destructive) { Task { await codex.signOut() } }
                    } else {
                        Button("Sign in with ChatGPT") { Task { await codex.signIn() } }
                    }
                    if let failure = codex.failure { Text(failure).font(.footnote).foregroundColor(.secondary) }
                } else {
                    Text("Codex is unavailable in this build. Local topic suggestions and manual tags still work.")
                }
            } header: { Text("Codex") } footer: {
                Text("The model runs remotely using your ChatGPT account's Codex allowance. Question text and cropped diagrams are sent only when you choose Classify with Codex. Saved topic indexes remain available offline.")
            }
            .disabled(codex.isClassifying || codex.isConnecting)
            if connection == .native {
                Section {
                    Picker("Model", selection: $model) {
                        Text("Codex default").tag("")
                        ForEach(codex.models) { Text($0.name).tag($0.id) }
                        if !model.isEmpty && !codex.models.contains(where: { $0.id == model }) {
                            Text("\(model) (unavailable)").tag(model)
                        }
                    }
                    Toggle("Fast mode", isOn: $fast)
                        .disabled(!fast && codex.selectedModel?.fastTier == nil)
                    Button("Refresh models") { Task { await codex.refreshAccount() } }
                } header: { Text("Classification model") } footer: {
                    Text("Models are loaded from Codex after sign-in. Fast mode uses the selected model’s Fast service tier and may consume more of your Codex allowance. Access depends on your account. Changes apply to the next paper.")
                }
                .disabled(codex.isClassifying || codex.isConnecting)
            }
            Section("Connection") {
                Picker("Use Codex", selection: $connection) {
                    ForEach(TopicClassifierConnection.allCases) { Text($0.label).tag($0) }
                }
                if connection == .bridge {
                    NavigationLink("Configure Terminal Bridge") { TopicBridgeSettingsView() }
                }
            }
        }
        .navigationTitle("Classifier Settings")
        .onChange(of: connection) { TopicServerSettings.connection = $0 }
        .task(id: connection) { if connection == .native { await codex.refreshAccount() } }
        .sheet(isPresented: Binding(get: { codex.signInURL != nil }, set: { shown in
            if !shown { Task { await codex.cancelSignIn() } }
        })) {
            if let url = codex.signInURL { CodexSignInBrowser(url: url).ignoresSafeArea() }
        }
    }
}

private struct CodexSignInBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

private struct TopicBridgeSettingsView: View {
    @State private var address = TopicServerSettings.address
    @State private var token = TopicServerSettings.token
    @State private var message: String?
    @State private var share: ShareItem?
    var body: some View {
        Form {
            Section {
                TextField("http://localhost:8765", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Bridge access token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save Connection") {
                    do {
                        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard value.isEmpty || URL(string: value).map({ ($0.scheme == "https" || ($0.scheme == "http" && $0.host == "localhost")) && $0.user == nil && $0.password == nil && $0.host != nil && $0.query == nil && $0.fragment == nil }) == true else { throw TopicIndexFailure.invalidServer }
                        try TopicServerSettings.save(address: value, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
                        message = "Connection saved. Return to Topical Questions to classify your papers."
                    } catch { message = error.localizedDescription }
                }
            } header: { Text("Codex bridge") } footer: {
                Text("Use localhost for a terminal running on this iPad, or HTTPS for another machine. The token protects the bridge; your ChatGPT login stays in the terminal. Classification needs an internet connection and uses your Codex account's limits. Cached topics work offline.")
            }
            Section("iPad terminal") {
                Link("iSH-AOK TestFlight (experimental)", destination: URL(string: "https://testflight.apple.com/join/X1flyiqE")!)
                Text("Use an ARM64 Linux environment. Codex support and memory use still need a device check. Keep the terminal visible beside Inkwell while classifying; iPadOS may suspend it in the background.").font(.footnote).foregroundColor(.secondary)
                Button("Export terminal bridge & setup notes") {
                    let names = [("inkwell_topic_bridge", "py"), ("README", "md")]
                    let urls = names.compactMap { Bundle.main.url(forResource: $0.0, withExtension: $0.1, subdirectory: "TopicBridge") }
                    if urls.count == names.count { share = ShareItem(urls: urls) }
                    else { message = "The terminal bridge files are missing from this app build." }
                }
            }
        }
        .navigationTitle("Terminal Bridge")
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .alert("Classifier connection", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK", role: .cancel) {} } message: { Text(message ?? "") }
    }
}

/// Browse the intersection of any selected syllabus topics.
@MainActor
struct TopicCombinationPicker: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var index: TopicQuestionIndex
    let catalog: ModuleTopicCatalog
    let allowedPaperIDs: Set<UUID>
    @Binding var selection: [TopicalQuestion]
    @State private var selected: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(catalog.topics) { topic in
                    Button {
                        if selected.contains(topic.id) { selected.remove(topic.id) }
                        else { selected.insert(topic.id) }
                    } label: {
                        HStack {
                            Text(topic.name).foregroundColor(.primary)
                            Spacer()
                            Image(systemName: selected.contains(topic.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(Theme.accent)
                        }
                    }.buttonStyle(.borderless)
                }
            } header: { Text("Select two or more topics") }
            Section {
                if selected.count >= 2 {
                    NavigationLink {
                        TopicQuestionList(store: store, index: index, catalog: catalog,
                                          allowedPaperIDs: allowedPaperIDs, requiredTopicIDs: selected, selection: $selection)
                    } label: { Label("Show questions matching all selected topics", systemImage: "list.bullet") }
                } else {
                    Text("Select at least two topics to browse their shared questions.")
                        .foregroundColor(.secondary)
                }
                if !selected.isEmpty { Button("Clear selection") { selected.removeAll() } }
            }
        }
        .navigationTitle("Combine Topics")
    }
}

@MainActor
struct TopicQuestionList: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var index: TopicQuestionIndex
    let catalog: ModuleTopicCatalog
    var allowedPaperIDs: Set<UUID>
    var topicID: String? = nil
    var requiredTopicIDs: Set<String> = []
    var needsReview = false
    @Binding var selection: [TopicalQuestion]
    @State private var search = ""
    @State private var difficultyFilter = "all"
    @State private var errorMessage: String?

    private var questions: [TopicalQuestion] {
        index.papers.filter { allowedPaperIDs.contains($0.key) }.values.filter { $0.catalog.code == catalog.code }.flatMap { $0.questions }.filter {
            (difficultyFilter == "all" || (difficultyFilter == "unrated" ? $0.difficulty == nil : $0.difficulty == difficultyFilter))
                && (topicID == nil || $0.topicIDs.contains(topicID!))
                && $0.matchesAllTopics(requiredTopicIDs)
                && (!needsReview || $0.topicIDs.isEmpty || (!$0.topicsReviewed && $0.topicSource != "Codex"))
                && (search.isEmpty || ($0.paperTitle + " " + $0.label + " " + $0.text).localizedCaseInsensitiveContains(search))
        }.sorted { ($0.paperTitle + $0.label).localizedStandardCompare($1.paperTitle + $1.label) == .orderedAscending }
    }

    var body: some View {
        List {
            Picker("Difficulty", selection: $difficultyFilter) {
                Text("All").tag("all")
                Text("Easy").tag("easy")
                Text("Medium").tag("medium")
                Text("Hard").tag("hard")
                Text("Unrated").tag("unrated")
            }
            Button("Add all matching questions (\(questions.count))") {
                var existing = Set(selection.map(\.id))
                for question in questions where existing.insert(question.id).inserted {
                    selection.append(question)
                }
            }.disabled(questions.isEmpty)
            if questions.isEmpty { Text("No matching questions yet. Index your papers, or review their topic tags.").foregroundColor(.secondary) }
            ForEach(questions) { question in
                HStack(spacing: 12) {
                    Button {
                        if let position = selection.firstIndex(where: { $0.id == question.id }) { selection.remove(at: position) }
                        else { selection.append(question) }
                    } label: {
                        Image(systemName: selection.contains { $0.id == question.id } ? "checkmark.circle.fill" : "plus.circle")
                            .font(.title2).frame(width: 44, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("Select or deselect \(question.label)")
                    NavigationLink {
                        TopicQuestionEditor(question: question, url: store.paths(for: question.noteID).pdf,
                                            pageCount: index.papers[question.noteID]?.pageCount ?? 1) { updated in
                            try await index.update(updated, catalog: catalog, url: store.paths(for: updated.noteID).pdf)
                            if let position = selection.firstIndex(where: { $0.id == updated.id }) { selection[position] = updated }
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            QuestionImagePreview(url: store.paths(for: question.noteID).pdf, question: question)
                            VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(question.label).font(.headline); if question.difficulty == "hard" { Image(systemName: "star.fill").foregroundColor(.orange).accessibilityLabel("Codex rated this question hard") } }
                            Text(question.paperTitle).font(.subheadline)
                            if let difficulty = question.difficulty { Text(difficulty.capitalized).font(.caption.bold()).foregroundColor(Theme.accent) }
                            Text(catalog.topics.filter { question.topicIDs.contains($0.id) }.map { $0.name }.joined(separator: " · "))
                                .font(.caption).foregroundColor(Theme.accent)
                            Text(question.pageLabel + " · " + question.topicSource).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(topicID.flatMap { id in catalog.topics.first { $0.id == id }?.name }
            ?? (!requiredTopicIDs.isEmpty ? "Combined Topics" : (needsReview ? "Needs Review" : "All Questions")))
        .searchable(text: $search, prompt: "Find a question or paper")
        .alert("Couldn't save tags", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
}

private struct TopicQuestionEditor: View {
    @State var question: TopicalQuestion
    let url: URL
    let pageCount: Int
    let onSave: (TopicalQuestion) async throws -> Void
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                Text(question.paperTitle)
                QuestionFullPreview(url: url, question: question)
                NavigationLink("Adjust Crop") {
                    QuestionCropView(url: url, pageCount: pageCount, question: question) { updated in
                        saving = true
                        Task { @MainActor in
                            do { try await onSave(updated); question = updated }
                            catch { failure = error.localizedDescription }
                            saving = false
                        }
                    }
                }
            }
            if let evidence = question.examinerEvidence, let reportURL = URL(string: evidence.url) {
                Section("Examiner report evidence") {
                    Text(evidence.excerpt).textSelection(.enabled)
                    Link("Open Pearson report · page \(evidence.reportPage)", destination: reportURL)
                    Text("The excerpt was checked against the matching report. Verify its context before relying on the star.").font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle(question.label)
        .disabled(saving)
        .alert("Couldn't save crop", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { Button("OK", role: .cancel) {} } message: { Text(failure ?? "") }
    }
}
