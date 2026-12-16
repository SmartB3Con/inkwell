import SwiftUI

// MARK: - Top navigation bar
// Library · page time · Undo/Redo · Title (info) · Search · Timer · Replay · Versions · ChatGPT ·
// Add page · Share · More · Pages. One row, nothing overlaps: the title shrinks first.

struct EditorNavBar: View {
    @ObservedObject var session: NoteSession
    @ObservedObject var chrome: EditorChrome
    @Binding var showPages: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showInfo = false
    @State private var hardQuestions: [TopicalQuestion] = []
    @State private var showHardQuestions = false

    let close: () -> Void
    let onRename: () -> Void
    let onPaper: () -> Void
    let onSettings: () -> Void
    let onShare: (ShareKind) -> Void
    let onSendToPC: () -> Void
    let onTakePhoto: () -> Void
    let onInsertPhoto: () -> Void
    let onInsertImageFile: () -> Void
    let onAppendPDF: () -> Void
    let onVersions: () -> Void
    let onFormulaSheet: () -> Void
    let onReplay: () -> Void
    let onAskChatGPT: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            navigationRow
            ScrollView(.horizontal, showsIndicators: false) {
                navigationRow.fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: 56)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.border.frame(height: 1) }
        .tint(Theme.accent)
        .onAppear { refreshHardQuestions() }
        .onChange(of: chrome.currentPageIndex) { _ in refreshHardQuestions() }
        .onReceive(NotificationCenter.default.publisher(for: .topicIndexDidChange)) { _ in refreshHardQuestions() }
    }

    private func refreshHardQuestions() {
        hardQuestions = session.hardQuestions(on: chrome.currentPageIndex)
    }

    private var navigationRow: some View {
        HStack(spacing: 0) {
            Button(action: close) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                    if sizeClass != .compact {
                        Text("Library")
                            .font(.system(size: 16))
                    }
                }
                .padding(.horizontal, 6)
                .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Back to library")

            PageTimeBadge(session: session, chrome: chrome, activity: session.activity, tracker: session.tracker)
                .padding(.horizontal, 4)

            HStack(spacing: 0) {
                barButton("arrow.uturn.backward", label: "Undo") { session.undo() }
                    .disabled(!chrome.canUndo)
                Divider().frame(height: 18)
                barButton("arrow.uturn.forward", label: "Redo") { session.redo() }
                    .disabled(!chrome.canRedo)
            }
            .background(Theme.inset.opacity(0.58), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Spacer(minLength: 8)
            titleButton
            if !hardQuestions.isEmpty {
                Button { showHardQuestions = true } label: {
                    Image(systemName: "star.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Hard questions on this page")
                .popover(isPresented: $showHardQuestions) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Hard questions", systemImage: "star.fill")
                            .font(.headline).foregroundColor(.orange)
                        ForEach(hardQuestions) { question in
                            Text(question.label + " - Codex rated hard")
                            if let evidence = question.examinerEvidence,
                               let url = URL(string: evidence.url) {
                                Link("Examiner report, page " + String(evidence.reportPage), destination: url)
                                    .font(.caption)
                            }
                        }
                    }
                    .padding()
                }
            }
            NoteTagButton(session: session)
            barButton(session.meta.completed == nil ? "checkmark.circle" : "checkmark.circle.fill",
                      active: session.meta.completed != nil,
                      label: session.meta.completed == nil ? "Mark as complete" : "Complete") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                session.setCompleted(session.meta.completed == nil)
            }
            .foregroundColor(session.meta.completed == nil ? nil : NoteProgressRing.doneGreen)
            Spacer(minLength: 8)

            SearchToggleButton(search: session.search) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if session.search.isActive {
                        session.closeSearch()
                    } else {
                        session.search.isActive = true
                    }
                }
            }
            TimerPill(timer: session.timer, activity: session.activity) { session.currentPageID }
            SpeedrunBarItem(session: session, chrome: chrome)
            StrokeMeterButton(session: session, meter: session.strokeMeter)
            // Tap: this page. Hold: the whole note.
            Menu {
                Button(action: onReplay) { Label("Replay This Page", systemImage: "play.rectangle") }
                Button { session.replayWholeNote() } label: { Label("Replay Whole Note", systemImage: "play.square.stack") }
            } label: {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
            } primaryAction: {
                onReplay()
            }
            .accessibilityLabel("Replay")
            .accessibilityHint("Replays this page. Touch and hold for the whole note.")
            barButton("clock.arrow.circlepath", active: session.showVersions, label: "Version history") {
                withAnimation(.easeInOut(duration: 0.22)) {
                    if session.showVersions {
                        session.closeVersions()
                    } else {
                        session.openVersions()
                    }
                }
            }
            chatGPTButton
            barButton("function", label: "Formula sheet") { onFormulaSheet() }
            barButton("plus.rectangle.on.rectangle", label: "Add page") { session.addPage() }
            shareMenu
            barButton("desktopcomputer", label: "Send to PC") { onSendToPC() }
            moreMenu
            barButton("sidebar.right", active: showPages && !session.showChatGPT && !session.showVersions, label: "Pages") {
                withAnimation(.easeInOut(duration: 0.22)) {
                    if session.showChatGPT || session.showVersions {
                        session.showChatGPT = false
                        session.closeVersions()
                        showPages = true
                    } else {
                        showPages.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 56)
    }

    /// The note's name: tap for info (created, last modified, rename).
    private var titleButton: some View {
        Button {
            showInfo = true
        } label: {
            HStack(spacing: 5) {
                Text(session.meta.title)
                    .font(Theme.TypeScale.noteTitle)
                    .lineLimit(1)
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .foregroundColor(.primary)
            .frame(minWidth: 44, maxWidth: 220, minHeight: 44)
        }
        .accessibilityLabel("Note info")
        .popover(isPresented: $showInfo) {
            NoteInfoView(
                session: session,
                onVersions: {
                    showInfo = false
                    withAnimation(.easeInOut(duration: 0.22)) { session.openVersions() }
                },
                onReplay: {
                    showInfo = false
                    onReplay()
                }
            )
        }
    }

    private func barButton(_ symbol: String, active: Bool = false, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .fill(active ? Theme.accent.opacity(0.14) : Color.clear)
                )
        }
        .accessibilityLabel(label)
    }

    /// Opens and closes search inside the note (⌘F with a keyboard).
    private struct SearchToggleButton: View {
        @ObservedObject var search: NoteSearch
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                            .fill(search.isActive ? Theme.accent.opacity(0.14) : Color.clear)
                    )
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("Search in note")
        }
    }

    /// Opens the ChatGPT side pane with the current page (or lasso selection) attached.
    private var chatGPTButton: some View {
        Button {
            if session.showChatGPT {
                withAnimation(.easeInOut(duration: 0.22)) { session.showChatGPT = false }
            } else {
                withAnimation(.easeInOut(duration: 0.22)) { onAskChatGPT() }
            }
        } label: {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 17))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .fill(session.showChatGPT ? Theme.accent.opacity(0.14) : Color.clear)
                )
        }
        .accessibilityLabel("Ask ChatGPT")
    }

    private var shareMenu: some View {
        Menu {
            Button(action: onSendToPC) { Label("Send to PC", systemImage: "desktopcomputer") }
            Button { onShare(.pdf) } label: { Label("Export as PDF", systemImage: "doc.richtext") }
            Button { onShare(.images) } label: { Label("Export Pages as Images", systemImage: "photo.on.rectangle") }
            Button { onShare(.inkwell) } label: { Label("Export Inkwell Note", systemImage: "square.and.arrow.up.on.square") }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Share")
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { showInfo = true } label: { Label("Note Info", systemImage: "info.circle") }
                Button(action: onRename) { Label("Rename", systemImage: "pencil") }
                Button(action: onPaper) { Label("Paper & Template", systemImage: "doc.richtext") }
                Button(action: onFormulaSheet) { Label("Formula Sheet", systemImage: "function") }
                Menu {
                    Button("Fit Width") { session.zoom(.fitWidth) }
                    Button("Fit Page") { session.zoom(.fitPage) }
                    Button("150%") { session.zoom(.percent(1.5)) }
                    Button("200%") { session.zoom(.percent(2)) }
                    Button("300%") { session.zoom(.percent(3)) }
                } label: {
                    Label("Zoom", systemImage: "plus.magnifyingglass")
                }
            }

            Section {
                Button(action: onAskChatGPT) { Label("Ask Codex About This Page", systemImage: "bubble.left.and.text.bubble.right") }
                Button { session.askChatGPTAboutDocument() } label: { Label("Ask Codex About This Note", systemImage: "doc.text.image") }
                Button(action: onReplay) { Label("Replay This Page", systemImage: "play.rectangle") }
                Button { session.replayWholeNote() } label: { Label("Replay Whole Note", systemImage: "play.square.stack") }
                Button(action: onVersions) { Label("Version History", systemImage: "clock.arrow.circlepath") }
            }

            Section {
                Button(action: onTakePhoto) { Label("Take Photo", systemImage: "camera") }
                Button(action: onInsertPhoto) { Label("Insert Photo", systemImage: "photo") }
                Button(action: onInsertImageFile) { Label("Insert Image from Files", systemImage: "folder") }
                Button(action: onAppendPDF) { Label("Import PDF Pages", systemImage: "doc.badge.plus") }
                if session.canCopyPrintedPage(at: chrome.currentPageIndex) {
                    Button { session.copyPrintedPageAsImage(at: chrome.currentPageIndex) } label: {
                        Label("Copy Paper as Movable Image", systemImage: "doc.on.doc")
                    }
                }
            }

            Section {
                Button(action: onSettings) { Label("Settings & Export App", systemImage: "gearshape") }
            }

            Section {
                Button(role: .destructive) {
                    session.clearPage(at: chrome.currentPageIndex)
                } label: {
                    Label("Clear This Page", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("More")
    }
}

// MARK: - Tag

/// The note's tag in the top bar (CW, Exercise, HW, Notes, Worksheet): tap to change it.
struct NoteTagButton: View {
    @ObservedObject var session: NoteSession
    @State private var editing = false

    var body: some View {
        Button {
            editing = true
        } label: {
            Group {
                if let tag = session.meta.tag {
                    NoteTagChip(tag: tag, showDetails: false)
                } else {
                    Image(systemName: "tag")
                        .font(.system(size: 16, weight: .medium))
                }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(session.meta.tag.map { "Tag: " + $0.kind.title } ?? "Tag this note")
        .popover(isPresented: $editing) {
            NoteTagEditor(session: session)
        }
    }
}

/// Classwork, Exercise (with the book page, exercise and questions), Homework, Notes, Worksheet.
struct NoteTagEditor: View {
    @ObservedObject var session: NoteSession
    @State private var page = ""
    @State private var exercise = ""
    @State private var questions = ""

    private var current: NoteTag.Kind? { session.meta.tag?.kind }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tag This Note").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(NoteTag.Kind.allCases) { kind in
                    kindButton(kind)
                }
            }
            if current == .exercise {
                VStack(spacing: 10) {
                    field("Book page", "e.g. 112", $page, keyboard: .numbersAndPunctuation)
                    field("Exercise", "e.g. 4C", $exercise, keyboard: .default)
                    field("Questions", "e.g. 1–5, 8, 11a", $questions, keyboard: .numbersAndPunctuation)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if current != nil {
                Button(role: .destructive) {
                    session.setTag(nil)
                } label: {
                    Label("Remove Tag", systemImage: "tag.slash")
                        .font(.subheadline)
                }
            }
        }
        .padding(20)
        .frame(width: 340)
        .animation(.easeInOut(duration: 0.2), value: current)
        .onAppear {
            page = session.meta.tag?.page ?? ""
            exercise = session.meta.tag?.exercise ?? ""
            questions = session.meta.tag?.questions ?? ""
        }
        .onChange(of: page) { _ in saveExercise() }
        .onChange(of: exercise) { _ in saveExercise() }
        .onChange(of: questions) { _ in saveExercise() }
    }

    private func kindButton(_ kind: NoteTag.Kind) -> some View {
        let selected = current == kind
        let color = Color(UIColor(hex: kind.colorHex))
        return Button {
            session.setTag(NoteTag(kind: kind, page: page, exercise: exercise, questions: questions))
        } label: {
            VStack(spacing: 5) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 18, weight: .semibold))
                Text(kind.title)
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 60)
            .foregroundColor(selected ? color : .primary)
            .background(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .fill(selected ? color.opacity(0.16) : Theme.inset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .stroke(selected ? color : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func field(_ title: String, _ hint: String, _ text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(width: 90, alignment: .leading)
            TextField(hint, text: text)
                .keyboardType(keyboard)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func saveExercise() {
        guard current == .exercise else { return }
        session.setTag(NoteTag(kind: .exercise, page: page, exercise: exercise, questions: questions))
    }
}

// MARK: - Floating toolbox (tools + favourites tray)

enum ToolboxPosition: String, CaseIterable {
    case top, bottom, left, right

    var title: String { rawValue.capitalized }
    var vertical: Bool { self == .left || self == .right }
    var alignment: Alignment {
        switch self {
        case .top: return .top
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}

struct FloatingToolbox: View {
    @ObservedObject var tools: ToolState
    @Binding var position: ToolboxPosition
    let onTakePhoto: () -> Void
    let onPhoto: () -> Void
    let onFile: () -> Void
    @State private var showStyles = false

    var body: some View {
        Group {
            if position.vertical {
                ViewThatFits(in: .vertical) {
                    verticalTools.fixedSize()
                    ScrollView(.vertical, showsIndicators: false) { verticalTools }
                }
                .fixedSize(horizontal: true, vertical: false)
                .inkwellSurface()
            } else {
                ChromeStrip {
                    HStack(spacing: 2) {
                        toolButtons
                        Divider().frame(height: 26).padding(.horizontal, 4)
                        photoButton
                        positionMenu
                        Divider().frame(height: 28).padding(.horizontal, 6)
                        StyleTray(tools: tools)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .inkwellSurface()
                }
            }
        }
    }

    private var verticalTools: some View {
        VStack(spacing: 2) {
            toolButtons
            Divider().frame(width: 26).padding(.vertical, 4)
            photoButton
            positionMenu
            Button { showStyles = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tool colours and sizes")
            .popover(isPresented: $showStyles) {
                StyleTray(tools: tools).padding(12)
            }
        }
        .padding(6)
    }

    private var toolButtons: some View {
        ForEach(EditorTool.allCases) { tool in
            ToolboxButton(tools: tools, tool: tool)
        }
    }

    private var photoButton: some View {
        Menu {
            Button(action: onTakePhoto) { Label("Take Photo", systemImage: "camera") }
            Button(action: onPhoto) { Label("Photo Library", systemImage: "photo.on.rectangle") }
            Button(action: onFile) { Label("Choose File", systemImage: "folder") }
        } label: {
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .foregroundColor(Color.primary.opacity(0.75))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Insert photo")
    }

    private var positionMenu: some View {
        Menu {
            ForEach(ToolboxPosition.allCases, id: \.rawValue) { option in
                Button { position = option } label: {
                    if position == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.3.group")
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Toolbar position")
    }
}

struct ToolboxButton: View {
    @ObservedObject var tools: ToolState
    let tool: EditorTool
    @State private var showSettings = false

    private var isSelected: Bool { tools.tool == tool }

    var body: some View {
        Button {
            if isSelected && tool.hasSettings {
                showSettings = true
            } else {
                tools.tool = tool
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                    .frame(height: 22)
                Capsule()
                    .fill(indicatorColor)
                    .frame(width: isSelected ? 22 : 14, height: 3.5)
                    .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 0.6)
                        .opacity(tools.preset(for: tool) == nil ? 0 : 1))
            }
            .frame(width: 44, height: 44)
            .foregroundColor(isSelected ? Theme.accent : Color.primary.opacity(0.75))
            .background(
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .fill(isSelected ? Theme.accent.opacity(0.14) : Color.clear)
                    .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(isSelected ? 0.28 : 0), lineWidth: 1))
            )
            .contentShape(Rectangle())
            .scaleEffect(isSelected ? 1 : 0.94)
            .animation(.spring(response: 0.28, dampingFraction: 0.75), value: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .popover(isPresented: $showSettings) {
            ToolSettingsView(tools: tools, tool: tool)
        }
    }

    private var indicatorColor: Color {
        if let hex = tools.preset(for: tool)?.colorHex {
            return Color(UIColor(hex: hex))
        }
        return Color.clear
    }
}

/// Notability's "style tray": favourite colours and sizes for the current tool, one tap away.
/// Tap the colour or size you already have to change it.
struct StyleTray: View {
    @ObservedObject var tools: ToolState
    @State private var showPalette = false
    /// The favourite colour / size being changed (its popover is open).
    @State private var editingColour: Int?
    @State private var editingWidth: Int?

    var body: some View {
        if let preset = tools.preset(for: tools.tool) {
            inkTray(preset)
        } else if tools.tool == .eraser {
            eraserTray
        } else {
            Text(hint)
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .lineLimit(1)
        }
    }

    private var hint: String {
        switch tools.tool {
        case .lasso: return "Circle ink or tap a shape or photo"
        case .text: return "Tap the page to type"
        case .hand: return "Scroll · move images & text"
        default: return ""
        }
    }

    private func inkTray(_ preset: InkPreset) -> some View {
        let tool = tools.tool
        let range = tools.widthRange(for: tool)
        return HStack(spacing: 4) {
            ForEach(0..<preset.colors.count, id: \.self) { index in
                Button {
                    if index == preset.colorIndex {
                        editingColour = index
                    } else {
                        tools.updatePreset(tool) { $0.colorIndex = index }
                    }
                } label: {
                    Circle()
                        .fill(Color(UIColor(hex: preset.colors[index])))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        .padding(5)
                        .overlay(
                            Circle()
                                .strokeBorder(Theme.accent, lineWidth: 2)
                                .opacity(index == preset.colorIndex ? 1 : 0)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Colour \(index + 1)")
                .popover(isPresented: showing($editingColour, index)) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Colour \(index + 1)").font(.headline)
                        ColourGrid(tools: tools, tool: tool)
                    }
                    .padding(20)
                    .frame(width: 320)
                }
            }

            // Every colour (palette + custom picker) for the selected favourite.
            Button {
                showPalette = true
            } label: {
                Circle()
                    .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    .frame(width: 24, height: 24)
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundColor(.white)
                            .shadow(radius: 1)
                    )
                    .padding(10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More colours")
            .popover(isPresented: $showPalette) {
                ToolSettingsView(tools: tools, tool: tools.tool)
            }

            Divider()
                .frame(height: 22)
                .padding(.horizontal, 4)

            ForEach(0..<preset.widths.count, id: \.self) { index in
                Button {
                    if index == preset.widthIndex {
                        editingWidth = index
                    } else {
                        tools.updatePreset(tool) { $0.widthIndex = index }
                    }
                } label: {
                    // Each dot is drawn at its real thickness (scaled to fit), in the pen's colour.
                    Circle()
                        .fill(Color(UIColor(hex: preset.colorHex)).opacity(tool == .highlighter ? 0.6 : 1))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                        .frame(width: Self.dotSize(preset.widths[index], range: range),
                               height: Self.dotSize(preset.widths[index], range: range))
                        .frame(width: 44, height: 44)
                        .background(
                            Circle().fill(index == preset.widthIndex ? Theme.accent.opacity(0.16) : Color.clear)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(Theme.accent, lineWidth: 1.5)
                                .opacity(index == preset.widthIndex ? 1 : 0)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(format: "Thickness %.1f points", preset.widths[index]))
                .popover(isPresented: showing($editingWidth, index)) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Thickness \(index + 1)").font(.headline)
                        InkPreview(
                            kind: tool == .pencil ? .pencil : (tool == .highlighter ? .highlighter : .pen),
                            style: tool == .pen ? preset.penStyle : .ballpoint,
                            width: preset.width,
                            color: UIColor(hex: preset.colorHex)
                        )
                        .frame(height: 56)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
                        ThicknessControl(tools: tools, tool: tool)
                    }
                    .padding(20)
                    .frame(width: 340)
                }
            }
        }
    }

    /// Open while `value` is `index`; closing it clears `value`.
    private func showing(_ value: Binding<Int?>, _ index: Int) -> Binding<Bool> {
        Binding(get: { value.wrappedValue == index }, set: { if !$0 { value.wrappedValue = nil } })
    }

    /// How big a thickness dot is: grows with the width, so thin sizes still look different.
    static func dotSize(_ width: Float, range: ClosedRange<Float>) -> CGFloat {
        let t = (width - range.lowerBound) / max(range.upperBound - range.lowerBound, 0.1)
        return 4 + 18 * CGFloat(max(0, min(1, t)).squareRoot())
    }

    private var eraserTray: some View {
        HStack(spacing: 4) {
            ForEach(0..<ToolState.eraserSizes.count, id: \.self) { index in
                Button {
                    tools.eraserSizeIndex = index
                } label: {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5)
                        .frame(width: CGFloat(8 + index * 6), height: CGFloat(8 + index * 6))
                        .frame(width: 44, height: 44)
                        .background(
                            Circle().fill(index == tools.eraserSizeIndex ? Theme.accent.opacity(0.16) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }

            Divider()
                .frame(height: 22)
                .padding(.horizontal, 4)

            eraserModeButton("Partial", partial: true)
            eraserModeButton("Whole", partial: false)
        }
    }

    private func eraserModeButton(_ title: String, partial: Bool) -> some View {
        let selected = tools.partialEraser == partial
        return Button {
            tools.partialEraser = partial
        } label: {
            Text(title)
                .font(Theme.TypeScale.label)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .foregroundColor(selected ? Theme.accent : Color.primary)
                .background(Capsule().fill(selected ? Theme.accent.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
    }
}
