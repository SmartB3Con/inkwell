import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Owns the NoteSession for one open note.
struct EditorHost: View {
    @StateObject private var session: NoteSession
    private let initialSearch: String?
    private let close: () -> Void

    init(meta: NoteMeta, store: NoteStore, initialSearch: String? = nil, close: @escaping () -> Void) {
        _session = StateObject(wrappedValue: NoteSession(meta: meta, store: store))
        self.initialSearch = initialSearch
        self.close = close
    }

    var body: some View {
        NoteEditorView(session: session) {
            // Saves – or deletes a new note you left untouched.
            session.finishEditing()
            close()
        }
        .onAppear {
            if let query = initialSearch, !query.isEmpty { session.startSearch(query) }
        }
    }
}

struct NoteEditorView: View {
    @ObservedObject var session: NoteSession
    let close: () -> Void

    @AppStorage("Inkwell.showPages") private var showPages = true
    @AppStorage("Inkwell.toolboxPosition") private var toolboxPositionRaw = ToolboxPosition.top.rawValue
    @State private var shareItem: ShareItem?
    @State private var showPaper = false
    @State private var showSettings = false
    @State private var showRename = false
    @State private var titleDraft = ""
    @State private var takePhoto = false
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showImporter = false
    @State private var importPurpose: ImportPurpose = .image
    @State private var errorText: String?
    @State private var showFormulaSheet = false
    @State private var formulaSheetWidth: Double = 0.4
    @State private var showFormulaPicker = false
    @State private var showPC = false
    @State private var sendingToPC = false
    @State private var pcReceipt: String?

    private enum ImportPurpose {
        case image, pdf
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorNavBar(
                session: session,
                chrome: session.chrome,
                showPages: $showPages,
                close: close,
                onRename: {
                    titleDraft = session.meta.title
                    showRename = true
                },
                onPaper: { showPaper = true },
                onSettings: { showSettings = true },
                onShare: share,
                onSendToPC: sendToPC,
                onTakePhoto: { takePhoto = true },
                onInsertPhoto: { showPhotoPicker = true },
                onInsertImageFile: {
                    importPurpose = .image
                    showImporter = true
                },
                onAppendPDF: {
                    importPurpose = .pdf
                    showImporter = true
                },
                onVersions: {
                    withAnimation(.easeInOut(duration: 0.22)) { session.openVersions() }
                },
                onFormulaSheet: { showFormulaSheet.toggle() },
                onReplay: { session.replay(pageIndex: session.chrome.currentPageIndex) },
                onAskChatGPT: { session.askChatGPT() }
            )
            Divider()

            HStack(spacing: 0) {
                workspace
                if session.showChatGPT {
                    Divider()
                    ChatGPTPane(bridge: session.chatGPT, request: session.chatGPTRequest) {
                        withAnimation(.easeInOut(duration: 0.22)) { session.showChatGPT = false }
                    }
                    .transition(.move(edge: .trailing))
                } else if session.showVersions {
                    Divider()
                    VersionHistoryPane(session: session) {
                        withAnimation(.easeInOut(duration: 0.22)) { session.closeVersions() }
                    }
                    .transition(.move(edge: .trailing))
                } else if showPages {
                    Divider()
                    PagesSidebar(session: session, chrome: session.chrome) {
                        withAnimation(.easeInOut(duration: 0.22)) { showPages = false }
                    }
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .background(Color(Theme.canvasBackground))
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                BannerView(store: session.store)
                PencilToastView(tools: session.tools)
            }
            .padding(.top, 70)
        }
        .modifier(TimerFinishedAlert(timer: session.timer) { session.markWithChatGPT() })
        .fullScreenCover(item: $session.replayTarget) { target in
            ReplayView(session: session, pageID: target.id, wholeNote: target.wholeNote)
        }
        .onChange(of: session.reopenRequested) { reopen in
            guard reopen else { return }
            let id = session.meta.id
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                session.store.pendingOpenNoteID = id
            }
        }
        .overlay {
            if session.isBusy {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(session.busyMessage).font(Theme.TypeScale.label)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.surfaceRadius, style: .continuous))
                }
            }
        }
        .sheet(isPresented: $showPaper) {
            PaperSettingsView(session: session)
        }
        .sheet(isPresented: $showSettings) {
            InkSettingsView(tools: session.tools)
        }
        .sheet(item: $session.conversion) { request in
            ConversionSheet(session: session, request: request)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.urls)
        }
        .sheet(isPresented: $showPC) {
            PCConnectionView(onConnected: { showPC = false; sendToPC() })
        }
        .alert("Sent to PC", isPresented: Binding(get: { pcReceipt != nil }, set: { if !$0 { pcReceipt = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(pcReceipt ?? "") }
        .overlay(alignment: .bottom) {
            if sendingToPC {
                ProgressView("Sending note to PC…").padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)).padding(.bottom, 70)
            }
        }
        .fileImporter(isPresented: $showFormulaPicker, allowedContentTypes: [.pdf]) { result in
            do {
                let source = try result.get()
                try FormulaSheetStore.save(source)
                FormulaSheetStore.change.send()
            } catch { errorText = "Couldn’t open the formula sheet: " + error.localizedDescription }
        }
        .capturePhoto(requested: $takePhoto) { session.addImage($0) }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { item in
            guard let item = item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    session.addImage(image)
                } else {
                    errorText = "Couldn't load that photo."
                }
                photoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importPurpose == .pdf ? [.pdf] : [.image],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert("Rename Note", isPresented: $showRename) {
            TextField("Title", text: $titleDraft)
            Button("Cancel", role: .cancel) {}
            Button("Save") { session.rename(to: titleDraft) }
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } }),
            presenting: errorText
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        // Also fires when a full-screen replay covers the note, so this only pauses and saves;
        // closing (and removing an untouched new note) happens on the Library button.
        .onAppear { session.resume() }
        .onDisappear { session.suspend() }
    }

    private var workspace: some View {
        ZStack {
            notepad
            // An earlier version, read only, over the note (from the Versions pane).
            if let version = session.previewVersion {
                VersionPreview(session: session, version: version)
                    .id(version.id)
                    .transition(.opacity)
            }
        }
    }

    private var notepad: some View {
        PDFEditorView(session: session)
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay(alignment: toolboxPosition.alignment) {
                FloatingToolbox(tools: session.tools, position: Binding(
                    get: { toolboxPosition },
                    set: { toolboxPositionRaw = $0.rawValue }
                ), onTakePhoto: { takePhoto = true }, onPhoto: { showPhotoPicker = true }, onFile: {
                    importPurpose = .image
                    showImporter = true
                })
                .padding(.horizontal, toolboxPosition.vertical ? 12 : 0)
                .padding(.vertical, toolboxPosition.vertical ? 8 : 0)
                .padding(.bottom, toolboxPosition == .top ? 0 : inspectorHeight)
            }
            .overlay(alignment: .topTrailing) {
                if showFormulaSheet {
                    GeometryReader { geometry in
                        ZStack(alignment: .topTrailing) {
                            Color.black.opacity(0.001)
                                .contentShape(Rectangle())
                                .onTapGesture { showFormulaSheet = false }
                            FormulaSheetPanel(widthFraction: $formulaSheetWidth, onClose: { showFormulaSheet = false }, onChoose: { showFormulaPicker = true })
                                .frame(width: min(geometry.size.width - 24, max(260, geometry.size.width * CGFloat(formulaSheetWidth))),
                                       height: min(geometry.size.height - 24, max(280, geometry.size.height * 0.78)))
                                .padding(12)
                        }
                    }
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    NoteSearchOverlay(session: session, search: session.search)
                    ZoomReadout(chrome: session.chrome)
                }
                .padding(.top, toolboxPosition == .top ? 78 : 12)
            }
            .overlay(alignment: .bottom) {
                bottomBar
                    .padding(.bottom, 12)
                    .animation(.easeInOut(duration: 0.2), value: session.inkSelection)
            }
            .overlay(alignment: .bottomTrailing) {
                PageCounter(session: session, chrome: session.chrome)
                    .padding(.trailing, toolboxPosition == .right ? 82 : 18)
                    .padding(.bottom, inspectorHeight + (toolboxPosition == .bottom ? 86 : 18))
            }
    }

    private var toolboxPosition: ToolboxPosition {
        ToolboxPosition(rawValue: toolboxPositionRaw) ?? .top
    }

    private var inspectorHeight: CGFloat {
        if session.inkSelection != nil || session.selectedObjectID != nil { return 92 }
        return session.showPaperPicker ? 126 : 0
    }

    @ViewBuilder
    private var bottomBar: some View {
        if let info = session.inkSelection {
            InkSelectionBar(session: session, info: info)
        } else if session.selectedObjectID != nil {
            ObjectInspector(session: session)
        } else if session.showPaperPicker {
            PaperPickerBar(session: session) {
                importPurpose = .pdf
                showImporter = true
            }
        }
    }

    private func share(_ kind: ShareKind) {
        session.export(kind) { urls in
            if let urls = urls, !urls.isEmpty {
                shareItem = ShareItem(urls: urls)
            } else {
                errorText = "Couldn't prepare the export."
            }
        }
    }

    private func sendToPC() {
        guard !sendingToPC else { return }
        guard PCBridge.shared.isPaired else { showPC = true; return }
        sendingToPC = true
        let id = session.meta.id
        let title = session.meta.title
        session.export(.pdf) { urls in
            guard let file = urls?.first else {
                sendingToPC = false; errorText = "Couldn't prepare the note for your PC."; return
            }
            Task { @MainActor in
                defer {
                    sendingToPC = false
                    if file.deletingLastPathComponent().deletingLastPathComponent() == NoteExporter.exportRoot {
                        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    }
                }
                do {
                    try await PCBridge.shared.send(file: file, noteID: id, title: title)
                    pcReceipt = "\(title) is saved in Inkwell on PC, including its handwriting and images."
                } catch { errorText = PCBridge.describe(error) }
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorText = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            if importPurpose == .pdf {
                if !session.appendPDF(at: url) {
                    errorText = "Couldn't read that PDF."
                }
            } else {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let image = UIImage(contentsOfFile: url.path) {
                    session.addImage(image)
                } else {
                    errorText = "Couldn't read that image."
                }
            }
        }
    }
}

/// "125%" bubble while pinching.
struct ZoomReadout: View {
    @ObservedObject var chrome: EditorChrome

    var body: some View {
        Group {
            if chrome.showZoomHUD {
                ZoomHUD(percent: chrome.zoomPercent)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: chrome.showZoomHUD)
    }
}
