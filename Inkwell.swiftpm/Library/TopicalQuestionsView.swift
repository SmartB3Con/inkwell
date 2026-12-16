import SwiftUI
import PDFKit
import UIKit

@MainActor
private final class TopicalIndexCoordinator: ObservableObject {
    static let shared = TopicalIndexCoordinator()
    struct Run: Identifiable {
        let id: UUID
        let name: String
        let useCodex: Bool
        var status: String
        var details: String? = nil
        var isActive = true
    }

    private struct Job {
        let notes: [NoteMeta]
        let subject: Folder
        let store: NoteStore
        let useCodex: Bool
        let index: TopicQuestionIndex
    }

    private final class IndexReference {
        weak var value: TopicQuestionIndex?
        init(_ value: TopicQuestionIndex) { self.value = value }
    }

    @Published private(set) var runs: [UUID: Run] = [:]
    private var indexes: [UUID: IndexReference] = [:]
    private var pending: [Job] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private(set) var codexSubject: UUID?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var expired = false

    func index(for subject: UUID) -> TopicQuestionIndex {
        if let index = indexes[subject]?.value { return index }
        indexes = indexes.filter { $0.value.value != nil }
        let index = TopicQuestionIndex()
        indexes[subject] = IndexReference(index)
        return index
    }

    func stop(_ id: UUID) {
        if let task = tasks[id] {
            runs[id]?.status = "Stopping…"
            task.cancel()
        } else if let position = pending.firstIndex(where: { $0.subject.id == id }) {
            pending.remove(at: position)
            runs[id]?.isActive = false
            runs[id]?.status = "Removed from queue."
            schedule()
        }
    }

    func start(notes: [NoteMeta], subject: Folder, store: NoteStore, useCodex: Bool) {
        guard runs[subject.id]?.isActive != true, !notes.isEmpty else { return }
        runs[subject.id] = Run(id: subject.id, name: subject.name, useCodex: useCodex,
                               status: useCodex ? "Waiting for Codex…" : "Waiting to index locally…")
        pending.append(Job(notes: notes, subject: subject, store: store, useCodex: useCodex,
                           index: index(for: subject.id)))
        schedule()
    }

    private func schedule() {
        // Keep OCR and PDF rendering within the iPad's memory budget.
        let localLimit = 2
        while let position = pending.firstIndex(where: { job in
            if job.useCodex { return codexSubject == nil }
            let localCount = tasks.count - (codexSubject == nil ? 0 : 1)
            return localCount < localLimit
        }) {
            begin(pending.remove(at: position))
        }
    }

    private func begin(_ job: Job) {
        let (notes, subject, store, useCodex) = (job.notes, job.subject, job.store, job.useCodex)
        let id = subject.id
        let index = job.index
        if useCodex {
            codexSubject = id
            expired = false
            NativeCodexClient.shared.backgroundClassificationAllowed = true
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Classify topical papers") { [weak self] in
                Task { @MainActor in
                    guard let self, self.codexSubject == id else { return }
                    self.expired = true
                    self.stop(id)
                    self.endBackgroundTask()
                }
            }
        }
        runs[id]?.status = "Preparing question index…"
        tasks[id] = Task { @MainActor in
            defer {
                tasks[id] = nil
                runs[id]?.isActive = false
                if useCodex {
                    endBackgroundTask()
                    codexSubject = nil
                }
                schedule()
            }
            var problems: [String] = []
            var empty: [String] = []
            var incomplete: [String] = []
            var indexed = 0
            for (number, paper) in notes.enumerated() {
                if Task.isCancelled { break }
                if useCodex && TopicServerSettings.connection == .native { NativeCodexClient.shared.prepareActivity() }
                runs[id]?.status = "\(number + 1)/\(notes.count) · \(paper.title)"
                let catalog = store.folders.first { $0.id == subject.id }?.topicCatalog
                // Publish additions even if classification stops after a saved batch.
                defer {
                    if let saved = index.papers[paper.id]?.catalog {
                        let current = store.folders.first { $0.id == subject.id }?.topicCatalog
                        let compatible = current.map { original in
                            original.code == saved.code && saved.topics.count >= original.topics.count
                                && zip(original.topics, saved.topics).allSatisfy { $0.0.id == $0.1.id }
                        } ?? true
                        if compatible && current != saved { store.setTopicCatalog(saved, for: subject.id) }
                    }
                }
                do {
                    let result = try await index.index(note: paper, url: store.paths(for: paper.id).pdf, catalog: catalog, useCodex: useCodex) { detail in
                        self.runs[id]?.status = "\(number + 1)/\(notes.count) · \(paper.title) · \(detail)"
                    }
                    indexed += 1
                    if result.questions.isEmpty { empty.append(paper.title) }
                    else if let expected = result.expectedQuestionCount {
                        let detected = result.questions.filter { $0.id.hasPrefix("\(paper.id)-q") }.count
                        if detected < expected {
                            incomplete.append("\(paper.title): found \(detected) of \(expected) questions listed on the cover.")
                        }
                    }
                } catch is CancellationError {
                    if Task.isCancelled { break }
                    problems.append("\(paper.title): Codex or the indexing service interrupted this request. Retry the paper.")
                } catch { problems.append("\(paper.title): \(error.localizedDescription)") }
            }
            if Task.isCancelled {
                runs[id]?.status = useCodex && expired ? "Paused by iPad after \(indexed) of \(notes.count) papers. Completed results were saved." : "Stopped after \(indexed) of \(notes.count) papers."
                return
            }
            let questionCount = notes.reduce(0) { $0 + (index.papers[$1.id]?.questions.count ?? 0) }
            let classifiedCount = notes.reduce(0) { count, note in
                count + (index.papers[note.id]?.questions.filter { $0.hasCurrentClassification && $0.topicSource.hasPrefix("Codex") }.count ?? 0)
            }
            if useCodex {
                runs[id]?.status = "Codex classified \(classifiedCount) of \(questionCount) detected questions in \(indexed) of \(notes.count) papers."
            } else {
                runs[id]?.status = "Detected \(questionCount) questions in \(indexed) of \(notes.count) papers."
            }
            var messages: [String] = []
            if !empty.isEmpty {
                messages.append("No questions detected in \(empty.count) paper(s): \(empty.prefix(5).joined(separator: ", ")). Tap Find and classify questions with Codex to retry. Select Terminal Bridge in Classifier Settings to send the PDF.")
            }
            if !incomplete.isEmpty { messages.append(incomplete.prefix(5).joined(separator: "\n")) }
            if !problems.isEmpty { messages.append(problems.prefix(5).joined(separator: "\n")) }
            if !messages.isEmpty {
                runs[id]?.details = messages.joined(separator: "\n\n")
                runs[id]?.status += " Tap Show indexing details for papers with missing questions or errors."
            }
        }
    }

    private func endBackgroundTask() {
        NativeCodexClient.shared.backgroundClassificationAllowed = false
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

/// A selection basket survives navigating back and forth between different papers.
@MainActor
struct TopicalQuestionsView: View {
    @ObservedObject var store: NoteStore
    let subject: Folder
    let onCreated: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: [TopicalQuestion] = []
    @State private var title = ""
    @State private var search = ""
    @State private var excludedPapers: Set<UUID> = []
    @State private var creating = false
    @State private var failure: String?
    @ObservedObject private var coordinator = TopicalIndexCoordinator.shared
    @ObservedObject private var topicIndex: TopicQuestionIndex
    @State private var showPaperLords = false
    @State private var showIndexingStatus = false
    @State private var showPaperFilter = false

    init(store: NoteStore, subject: Folder, onCreated: @escaping (UUID) -> Void) {
        self.store = store
        self.subject = subject
        self.onCreated = onCreated
        self._topicIndex = ObservedObject(wrappedValue: TopicalIndexCoordinator.shared.index(for: subject.id))
    }

    private var run: TopicalIndexCoordinator.Run? { coordinator.runs[subject.id] }
    private var indexing: Bool { run?.isActive == true }

    private var catalog: ModuleTopicCatalog? { store.folders.first { $0.id == subject.id }?.topicCatalog }
    private var inferredCatalog: ModuleTopicCatalog? {
        if let catalog = catalog { return catalog }
        if let module = PastPaperSorter.module(in: subject.name) {
            return SpecificationTopics.catalog(code: module.code)
        }
        let name = subject.name.lowercased()
        let range = NSRange(name.startIndex..., in: name)
        let mechanics = try? NSRegularExpression(pattern: #"\b(?:m\s*2|mechanics\s*2)\b"#)
        if mechanics?.firstMatch(in: name, range: range) != nil {
            return SpecificationTopics.catalog(code: "WME02")
        }
        let further = try? NSRegularExpression(pattern: #"\b(?:fp\s*([123])|further\s+(?:pure|mathematics)\s*([123]))\b"#)
        if let match = further?.firstMatch(in: name, range: range) {
            for group in 1...2 {
                if let number = Range(match.range(at: group), in: name) {
                    return SpecificationTopics.catalog(code: "WFM0\(name[number])")
                }
            }
        }
        return nil
    }
    private var sourcePapers: [NoteMeta] {
        store.notes.filter { $0.folderID == subject.id && !$0.pages.isEmpty }
    }
    private var includedPaperIDs: Set<UUID> { Set(sourcePapers.map(\.id)).subtracting(excludedPapers) }

    private var papers: [NoteMeta] {
        let query = SearchQuery(search)
        return store.notes.filter { note in
            note.folderID == subject.id
                && !note.pages.isEmpty
                && (query.isEmpty || query.nameHit(in: note) != nil)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Document title, e.g. Integration practice", text: $title)
                } header: { Text("New topical document") }

                Section {
                    Button { showPaperLords = true } label: { Label("Import papers from PaperLords", systemImage: "square.and.arrow.down.on.square") }
                    NavigationLink {
                        ModuleTopicsEditor(catalog: catalog, subjectName: subject.name) { store.setTopicCatalog($0, for: subject.id) }
                    } label: { Label(catalog.map { "\($0.name) · \($0.code)" } ?? "Module & Topics", systemImage: "square.stack.3d.up") }
                    NavigationLink { TopicClassifierSettingsView() } label: { Label("Classifier Settings", systemImage: "network") }
                    Button {
                        showIndexingStatus = true
                    } label: {
                        Label("Indexing Status (\(coordinator.runs.values.filter { $0.isActive }.count) active)",
                              systemImage: "list.bullet.rectangle")
                    }
                    if indexing, let run {
                        ProgressView(run.status)
                        Button("Stop indexing", role: .cancel) { coordinator.stop(subject.id) }
                    } else {
                        Button("Find and classify questions with Codex") { startIndex(useCodex: true) }
                        Button("Index without Codex") { startIndex(useCodex: false) }
                        if let run {
                            Text(run.status).font(.caption).foregroundColor(.secondary)
                            if let details = run.details {
                                Button("Show indexing details") { failure = details }
                            }
                        }
                    }
                } header: { Text("Module index") } footer: {
                    Text("FP1–FP3, M2 and Physics/Chemistry Units 4–6 include specification topic lists. Local matches need review. Codex uses your ChatGPT sign-in to tag question text and diagrams against all relevant topics. Results are saved for offline browsing.")
                }

                if coordinator.codexSubject == subject.id && TopicServerSettings.connection == .native {
                    CodexClassificationActivity()
                }

                if let catalog = catalog {
                    Section {
                        NavigationLink { TopicQuestionList(store: store, index: topicIndex, catalog: catalog, allowedPaperIDs: includedPaperIDs, selection: $selection) } label: {
                            Label("All indexed questions", systemImage: "list.bullet")
                        }
                        NavigationLink {
                            TopicCombinationPicker(store: store, index: topicIndex, catalog: catalog,
                                                   allowedPaperIDs: includedPaperIDs, selection: $selection)
                        } label: { Label("Combine topics", systemImage: "line.3.horizontal.decrease.circle") }
                        ForEach(catalog.topics) { topic in
                            NavigationLink {
                                TopicQuestionList(store: store, index: topicIndex, catalog: catalog, allowedPaperIDs: includedPaperIDs, topicID: topic.id, selection: $selection)
                            } label: {
                                HStack {
                                    Text(topic.name)
                                    Spacer()
                                    Text("\(topicIndex.papers.filter { includedPaperIDs.contains($0.key) }.values.filter { $0.catalog.code == catalog.code }.flatMap { $0.questions }.filter { $0.topicIDs.contains(topic.id) }.count)")
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        NavigationLink { TopicQuestionList(store: store, index: topicIndex, catalog: catalog, allowedPaperIDs: includedPaperIDs, needsReview: true, selection: $selection) } label: {
                            Label("Needs review / unclassified", systemImage: "tag")
                        }
                    } header: { Text("Browse by topic") } footer: { Text("A question with several tags appears under each topic. Adding it twice still selects it only once.") }
                }

                Section {
                    NavigationLink {
                        review
                    } label: {
                        Label("Selected questions (\(selection.count))", systemImage: "checklist")
                    }
                } footer: {
                    Text("Pick questions from several papers, then review their order. The new document will be saved in \(subject.name).")
                }

                Section {
                    Toggle("Choose specific papers", isOn: $showPaperFilter)
                        .disabled(indexing)
                        .onChange(of: showPaperFilter) { enabled in
                            if !enabled { excludedPapers.removeAll() }
                        }
                    if showPaperFilter {
                    if !papers.isEmpty {
                        let allSelected = papers.allSatisfy { !excludedPapers.contains($0.id) }
                        Button(allSelected ? "Deselect all" : "Select all") {
                            if allSelected { excludedPapers.formUnion(papers.map(\.id)) }
                            else { excludedPapers.subtract(papers.map(\.id)) }
                        }.disabled(indexing)
                    }
                    if papers.isEmpty {
                        Text("No papers in this module match the search.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(papers) { paper in
                        HStack {
                        Button {
                            if excludedPapers.contains(paper.id) { excludedPapers.remove(paper.id) }
                            else { excludedPapers.insert(paper.id) }
                        } label: {
                            Image(systemName: excludedPapers.contains(paper.id) ? "circle" : "checkmark.circle.fill")
                                .frame(width: 44, height: 44)
                        }.buttonStyle(.borderless).disabled(indexing)
                         .accessibilityLabel("Include \(paper.title) in topical papers")
                        NavigationLink {
                            TopicalPaperView(note: paper, url: store.paths(for: paper.id).pdf, index: topicIndex,
                                             catalog: catalog, selection: $selection, subjectID: subject.id) {
                                startIndex(useCodex: true, paper: paper)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc.text").foregroundColor(Theme.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(paper.title).lineLimit(2)
                                        if paper.origin != nil && store.isNew(paper) {
                                            Text("NEW").font(.caption2.bold()).foregroundColor(Theme.accent)
                                                .padding(4).background(Theme.accent.opacity(0.1), in: Capsule())
                                        }
                                    }
                                    Text("\(paper.pages.count) pages").font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                let count = selection.filter { $0.noteID == paper.id }.count
                                if count > 0 {
                                    Text("\(count) selected").font(.caption.weight(.semibold)).foregroundColor(Theme.accent)
                                }
                            }
                            .padding(.vertical, 5)
                        }
                        }
                    }
                    }
                } header: { Text("Past papers · \(sourcePapers.filter { !excludedPapers.contains($0.id) }.count) included") } footer: {
                    Text("All available papers are included automatically. Choose specific papers only if you want to narrow the results.")
                }
            }
            .searchable(text: $search, prompt: "Find a past paper")
            .navigationTitle("Topical Questions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(creating)
                }
            }
            .safeAreaInset(edge: .bottom) { createBar }
            .disabled(creating)
            .overlay { if creating { ProgressView("Creating document…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
            .alert("Topical Questions", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
        .sheet(isPresented: $showIndexingStatus) {
            NavigationStack {
                List {
                    let runs = coordinator.runs.values.sorted {
                        if $0.isActive != $1.isActive { return $0.isActive }
                        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    if runs.isEmpty { Text("No indexing jobs yet.").foregroundColor(.secondary) }
                    ForEach(runs) { run in
                        Section {
                            Text(run.status)
                            if let details = run.details {
                                Text(details).font(.footnote).foregroundColor(.secondary)
                            }
                            if run.isActive {
                                Button("Stop indexing", role: .destructive) { coordinator.stop(run.id) }
                            }
                        } header: {
                            Text(run.name + (run.useCodex ? " · Codex" : " · Local"))
                        }
                    }
                }
                .navigationTitle("Indexing Status")
                .toolbar { Button("Done") { showIndexingStatus = false } }
            }
        }
        .sheet(isPresented: $showPaperLords) {
            PaperLordsImportView(store: store, folderID: subject.id, module: catalog?.code ?? "")
        }
        .interactiveDismissDisabled(creating)
        .onAppear { if title.isEmpty { title = "\(subject.name) — Topical Questions" } }
        .task(id: sourcePapers.map { $0.id.uuidString + ":" + String($0.modifiedAt.timeIntervalSince1970) }.sorted().joined(separator: "|")) {
            let notes = sourcePapers
            await topicIndex.load(notes: notes, urls: Dictionary(uniqueKeysWithValues: notes.map { ($0.id, store.paths(for: $0.id).pdf) }))
        }
    }

    private func startIndex(useCodex: Bool, paper: NoteMeta? = nil) {
        guard !indexing else { return }
        if useCodex && !TopicClassifier.isConfigured {
            failure = "Open Classifier Settings and configure Codex. Select Terminal Bridge to send the original PDF."
            return
        }
        let notes = paper.map { [$0] } ?? sourcePapers.filter { !excludedPapers.contains($0.id) }
        guard !notes.isEmpty else { failure = sourcePapers.isEmpty ? "Import a paper to index its questions." : "No papers are included. Turn off the paper filter or include a paper."; return }
        if catalog == nil, let inferred = inferredCatalog { store.setTopicCatalog(inferred, for: subject.id) }
        coordinator.start(notes: notes, subject: subject, store: store, useCodex: useCodex)
    }

    private var review: some View {
        List {
            Section {
                if selection.isEmpty { Text("Choose questions from the past papers first.").foregroundColor(.secondary) }
                ForEach(selection) { question in
                    NavigationLink {
                        QuestionPreviewScreen(url: store.paths(for: question.noteID).pdf,
                                              pageCount: store.notes.first { $0.id == question.noteID }?.pages.count ?? 1,
                                              question: question) { updated in
                            if let index = selection.firstIndex(where: { $0.id == updated.id }) { selection[index] = updated }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(question.label).font(.headline)
                            Text(question.paperTitle).font(.subheadline)
                            Text(question.pageLabel).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { selection.remove(atOffsets: $0) }
                .onMove { selection.move(fromOffsets: $0, toOffset: $1) }
            } footer: { Text("Open a question to adjust its crop. Tap Edit to reorder, or swipe to remove.") }
        }
        .navigationTitle("Selected Questions")
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
    }

    private var createBar: some View {
        Button(action: create) {
            Label("Create Document · \(selection.count) questions", systemImage: "doc.badge.plus")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selection.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || creating)
        .padding()
        .background(.regularMaterial)
    }

    private func create() {
        creating = true
        let questions = selection
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedCatalog = catalog ?? topicIndex.papers.values.first?.catalog ?? inferredCatalog
        let sources = Dictionary(uniqueKeysWithValues: Set(questions.map { $0.noteID }).map { ($0, store.paths(for: $0).pdf) })
        Task { @MainActor in
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try TopicalQuestions.pdf(questions: questions, sources: sources, title: name)
                }.value
                let note = try store.createTopicalDocument(data: data, title: name, folderID: subject.id,
                    questions: questions, catalog: selectedCatalog)
                onCreated(note.id)
            } catch {
                failure = error.localizedDescription
            }
            creating = false
        }
    }
}

@MainActor
private struct CodexClassificationActivity: View {
    @ObservedObject private var codex = NativeCodexClient.shared

    var body: some View {
        Section {
            if !codex.activeModel.isEmpty { Text(codex.activeModel).font(.caption.weight(.semibold)) }
            Label(codex.activityStatus.isEmpty ? "Preparing paper for Codex…" : codex.activityStatus,
                  systemImage: codex.isClassifying ? "bubble.left.and.bubble.right" : "bubble.left")
                .font(.subheadline).foregroundColor(.secondary)
            if codex.progressMessages.isEmpty {
                Text("Codex’s messages will appear here when it sends an update.")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(codex.progressMessages) { message in
                                Text(message.text).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Color.clear.frame(height: 1).id("codex-latest")
                        }
                        .font(.subheadline).textSelection(.enabled)
                    }
                    .onChange(of: codex.progressMessages.map { $0.text }) { _ in
                        proxy.scrollTo("codex-latest", anchor: .bottom)
                    }
                }
                .frame(height: 220)
            }
        } header: { Text("Codex live updates") }
    }
}

@MainActor
private struct TopicalPaperView: View {
    let note: NoteMeta
    let url: URL
    @ObservedObject var index: TopicQuestionIndex
    let catalog: ModuleTopicCatalog?
    @Binding var selection: [TopicalQuestion]
    let subjectID: UUID
    let retryWithCodex: () -> Void
    @ObservedObject private var coordinator = TopicalIndexCoordinator.shared
    @State private var questions: [TopicalQuestion] = []
    @State private var reading = true
    @State private var pageCount = 0
    @State private var unavailable = false
    @State private var errorMessage: String?

    init(note: NoteMeta, url: URL, index: TopicQuestionIndex, catalog: ModuleTopicCatalog?,
         selection: Binding<[TopicalQuestion]>, subjectID: UUID, retryWithCodex: @escaping () -> Void) {
        self.note = note
        self.url = url
        self.index = index
        self.catalog = catalog
        self._selection = selection
        self.subjectID = subjectID
        self.retryWithCodex = retryWithCodex
    }

    private var indexedQuestions: [TopicalQuestion] {
        let saved = index.papers[note.id]?.questions ?? []
        let savedIDs = Set(saved.map(\.id))
        return saved + questions.filter { !savedIDs.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                Text("Select whole questions with +. Open a question to check or adjust its crop before adding it.")
                    .font(.subheadline).foregroundColor(.secondary)
                if pageCount > 0 {
                    NavigationLink {
                        QuestionCropView(url: url, pageCount: pageCount, question: manualQuestion) { add($0) }
                    } label: { Label("Select pages / crop a question", systemImage: "crop") }
                }
            }
            Section {
                if reading { ProgressView("Finding questions…") }
                else if unavailable {
                    Text("This paper couldn't be opened. It may be missing or password protected.").foregroundColor(.secondary)
                } else if indexedQuestions.isEmpty {
                    if let run = coordinator.runs[subjectID], run.isActive {
                        ProgressView(run.status)
                    } else {
                        Text("Local indexing couldn’t find the question boundaries.")
                            .foregroundColor(.secondary)
                        if TopicClassifier.isConfigured {
                            Button("Find questions with Codex", action: retryWithCodex)
                        } else {
                            NavigationLink("Configure Codex to find questions") { TopicClassifierSettingsView() }
                        }
                        if let run = coordinator.runs[subjectID], let details = run.details {
                            Text(details).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
                ForEach(indexedQuestions) { question in
                    HStack {
                        Button {
                            if let index = selection.firstIndex(where: { $0.id == question.id }) { selection.remove(at: index) }
                            else { selection.append(question) }
                        } label: {
                            Image(systemName: selection.contains { $0.id == question.id } ? "checkmark.circle.fill" : "plus.circle")
                                .font(.title2).foregroundColor(Theme.accent).frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Select or deselect \(question.label)")
                        NavigationLink {
                            QuestionPreviewScreen(url: url, pageCount: pageCount,
                                                  question: selection.first { $0.id == question.id } ?? question) { add($0) }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                QuestionImagePreview(url: url, question: question)
                                VStack(alignment: .leading, spacing: 4) {
                                HStack { Text(question.label).font(.headline); if question.difficulty == "hard" { Image(systemName: "star.fill").foregroundColor(.orange).accessibilityLabel("Codex rated this question hard") } }
                                Text(question.pageLabel).font(.caption).foregroundColor(.secondary)
                                if let difficulty = question.difficulty { Text(difficulty.capitalized).font(.caption.bold()).foregroundColor(Theme.accent) }
                                Text(question.topicSource).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            } header: { Text("Questions") }
        }
        .navigationTitle(note.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard reading else { return }
            let sourceNote = note
            let paperURL = url
            let worker = Task.detached(priority: .userInitiated) { () -> ([TopicalQuestion], Int) in
                guard let doc = TopicalQuestions.sourceDocument(at: paperURL), !doc.isLocked else { return ([], 0) }
                return (TopicalQuestions.detect(in: doc, note: sourceNote), doc.pageCount)
            }
            let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            questions = result.0
            pageCount = result.1
            unavailable = pageCount == 0
            reading = false
        }
        .alert("Couldn't save question index", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }

    private var manualQuestion: TopicalQuestion {
        TopicalQuestion(id: UUID().uuidString, noteID: note.id, paperTitle: note.title,
                        label: "Selected question", portions: [QuestionPortion(page: 0)])
    }

    private func add(_ question: TopicalQuestion) {
        if let index = selection.firstIndex(where: { $0.id == question.id }) { selection[index] = question }
        else { selection.append(question) }
        let module = index.papers[note.id]?.catalog ?? catalog
        if let module = module {
            Task { @MainActor in
                do { try await index.update(question, catalog: module, url: url) }
                catch { errorMessage = error.localizedDescription }
            }
        }
    }
}

struct QuestionPreviewScreen: View {
    let url: URL
    let pageCount: Int
    @State var question: TopicalQuestion
    let onUpdate: (TopicalQuestion) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(question.paperTitle).font(.subheadline).foregroundColor(.secondary)
                QuestionFullPreview(url: url, question: question)
                NavigationLink {
                    QuestionCropView(url: url, pageCount: pageCount, question: question) { updated in
                        question = updated
                        onUpdate(updated)
                    }
                } label: {
                    Label("Adjust Crop", systemImage: "crop")
                }.buttonStyle(.bordered)
            }.padding()
        }
        .navigationTitle(question.label)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct QuestionFullPreview: View {
    let url: URL
    let question: TopicalQuestion

    var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(question.portions.enumerated()), id: \.offset) { _, portion in
                QuestionFullPreviewPage(url: url, portion: portion)
            }
        }
    }
}

private struct QuestionFullPreviewPage: View {
    let url: URL
    let portion: QuestionPortion
    @State private var image: UIImage?
    @State private var loading = true
    @State private var retry = 0

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else {
                Button("Couldn't load preview · Retry") { retry += 1 }
                    .frame(maxWidth: .infinity, minHeight: 100)
            }
        }
        .task(id: "\(portion.page)-\(portion.top)-\(portion.bottom)-\(retry)") {
            image = nil
            loading = true
            let rendered = await QuestionPreviewRenderer.shared.render(url: url, portion: portion)
            if !Task.isCancelled { image = rendered; loading = false }
        }
    }
}

/// A question can run across pages; trim the first and last without losing its middle pages.
struct QuestionCropView: View {
    let url: URL
    let pageCount: Int
    let question: TopicalQuestion
    let onAdd: (TopicalQuestion) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var first: Int
    @State private var last: Int
    @State private var top: Double
    @State private var bottom: Double
    @State private var previewPage: Int
    @State private var preview: UIImage?
    @State private var loadingPreview = true
    @State private var previewRetry = 0

    init(url: URL, pageCount: Int, question: TopicalQuestion, onAdd: @escaping (TopicalQuestion) -> Void) {
        self.url = url
        self.pageCount = max(1, pageCount)
        self.question = question
        self.onAdd = onAdd
        let start = question.portions.first ?? QuestionPortion(page: 0)
        let end = question.portions.last ?? start
        _label = State(initialValue: question.label)
        let firstPage = max(0, min(start.page, max(0, pageCount - 1)))
        let lastPage = max(firstPage, min(end.page, max(0, pageCount - 1)))
        _first = State(initialValue: firstPage)
        _last = State(initialValue: lastPage)
        _top = State(initialValue: min(0.98, max(0, start.top.isFinite ? start.top : 0)))
        _bottom = State(initialValue: min(1, max(0.02, end.bottom.isFinite ? end.bottom : 1)))
        _previewPage = State(initialValue: firstPage)
    }

    private var valid: Bool { first < last || bottom - top >= 0.02 }
    private var previewTop: Double { previewPage == first ? top : 0 }
    private var previewBottom: Double { previewPage == last ? bottom : 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Question name", text: $label).textFieldStyle(.roundedBorder)
                Stepper("First page: \(first + 1)", value: $first, in: 0...last)
                    .onChange(of: first) { value in previewPage = value }
                Stepper("Last page: \(last + 1)", value: $last, in: first...(pageCount - 1))
                    .onChange(of: last) { value in previewPage = value }
                Text("Crop the first and last page. The highlighted area is kept, including every page between them.")
                    .font(.footnote).foregroundColor(.secondary)
                VStack(alignment: .leading) {
                    Text("Top of first page: \(Int(top * 100))%")
                    Slider(value: $top, in: 0...0.98).onChange(of: top) { _ in previewPage = first }
                    Text("Bottom of last page: \(Int(bottom * 100))%")
                    Slider(value: $bottom, in: 0.02...1).onChange(of: bottom) { _ in previewPage = last }
                }
                .font(.subheadline)
                Stepper("Preview page: \(previewPage + 1)", value: $previewPage, in: first...last)
                if let image = preview {
                    Image(uiImage: image)
                        .resizable().aspectRatio(contentMode: .fit)
                        .overlay {
                            GeometryReader { geometry in
                                ZStack(alignment: .top) {
                                    VStack(spacing: 0) {
                                        Color.black.opacity(0.5).frame(height: geometry.size.height * previewTop)
                                        Color.clear.frame(height: geometry.size.height * max(0, previewBottom - previewTop))
                                        Color.black.opacity(0.5)
                                    }
                                    Rectangle().stroke(Theme.accent, lineWidth: 2)
                                        .frame(height: geometry.size.height * max(0, previewBottom - previewTop))
                                        .offset(y: geometry.size.height * previewTop)
                                }
                            }
                            .allowsHitTesting(false)
                        }
                } else if loadingPreview { ProgressView().frame(maxWidth: .infinity, minHeight: 200) }
                else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Couldn't preview this page.").foregroundColor(.secondary)
                        Button("Retry preview") { previewRetry += 1 }
                    }
                }
                if !valid { Text("Move the bottom below the top to keep part of the question.").foregroundColor(.red) }
            }
            .padding()
        }
        .background(Theme.inset)
        .navigationTitle("Preview & Crop")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                var added = question
                added.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
                added.portions = (first...last).map { index in
                    QuestionPortion(page: index, top: index == first ? top : 0, bottom: index == last ? bottom : 1)
                }
                onAdd(added)
                dismiss()
            } label: {
                Label("Add / Update Question", systemImage: "checkmark.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!valid || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preview == nil)
            .padding().background(.regularMaterial)
        }
        .task(id: "\(previewPage)-\(previewRetry)") {
            preview = nil
            loadingPreview = true
            let index = previewPage
            let paperURL = url
            let image = await Task.detached(priority: .userInitiated) {
                TopicalQuestions.sourceDocument(at: paperURL)?.page(at: index)?.thumbnail(of: CGSize(width: 850, height: 1200), for: .cropBox)
            }.value
            if !Task.isCancelled {
                preview = image
                loadingPreview = false
            }
        }
    }
}

/// Shows the first cropped portion so diagrams are visible when selecting questions.
struct QuestionImagePreview: View {
    let url: URL
    let question: TopicalQuestion
    @State private var image: UIImage?
    @State private var loading = true
    @State private var retry = 0
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if loading { ProgressView() }
            else {
                Button { retry += 1 } label: {
                    Label("Preview unavailable · Retry", systemImage: "arrow.clockwise")
                        .font(.caption).multilineTextAlignment(.center)
                }.buttonStyle(.borderless)
            }
        }
        .frame(width: 180, height: 120)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
        .clipped()
        .task(id: "\(question.id)-\(question.portions.first?.page ?? -1)-\(question.portions.first?.top ?? 0)-\(question.portions.first?.bottom ?? 1)-\(retry)") {
            loading = true
            image = nil
            image = await QuestionPreviewRenderer.shared.render(url: url, portion: question.portions.first)
            if !Task.isCancelled { loading = false }
        }
    }
}


/// Serial rendering prevents a long list from decoding many PDFs simultaneously.
actor QuestionPreviewRenderer {
    static let shared = QuestionPreviewRenderer()
    func render(url: URL, portion: QuestionPortion?) -> UIImage? {
        guard !Task.isCancelled, let portion else { return nil }
        return autoreleasepool {
            guard let page = TopicalQuestions.sourceDocument(at: url)?.page(at: portion.page) else { return nil }
            let thumbnail = page.thumbnail(of: CGSize(width: 600, height: 850), for: .cropBox)
            guard let cg = thumbnail.cgImage else { return thumbnail }
            let top = max(0, min(1, portion.top)), bottom = max(top, min(1, portion.bottom))
            let rect = CGRect(x: 0, y: CGFloat(cg.height) * CGFloat(top), width: CGFloat(cg.width), height: CGFloat(cg.height) * CGFloat(bottom - top)).integral
            return cg.cropping(to: rect).map { UIImage(cgImage: $0) }
        }
    }
}
