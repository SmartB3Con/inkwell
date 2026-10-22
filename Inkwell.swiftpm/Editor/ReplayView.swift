import SwiftUI
import QuartzCore

/// Plays back the work on a page, sped up. Idle pauses are squeezed out; when you came back
/// later (another session) it shows exactly when, to the minute.
final class ReplayPlayer: NSObject, ObservableObject {
    struct Item {
        let start: Double        // replay seconds
        let duration: Double     // replay seconds
        let event: HistoryEvent
        let realTime: Double     // seconds since 2001
    }

    struct Session: Identifiable {
        let id: Int
        let startReal: Double
        var endReal: Double
        let startPlay: Double
        var endPlay: Double
    }

    @Published var position: Double = 0
    @Published private(set) var isPlaying = false
    @Published var speed: Double = 20
    /// Called when playing reaches the end (the whole-note replay goes on to the next page).
    var onFinish: (() -> Void)?

    let items: [Item]
    let sessions: [Session]
    let total: Double
    let background: UIImage?
    let pageSize: CGSize
    let activeSeconds: Double

    private static let sessionGap: Double = 600     // a break of 10 min starts a new session
    private static let idleCap: Double = 3          // longer pauses inside a session are shortened
    private static let pickupPause: Double = 2.5    // seconds the "picked up again" card shows
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    init(session: NoteSession, pageID: UUID) {
        let events = session.historyEvents(for: pageID).sorted { $0.time < $1.time }
        var items: [Item] = []
        var sessions: [Session] = []
        var play = 0.0
        var lastEnd: Double?

        for event in events {
            let time = event.time
            var realDuration = 0.0
            if case .add(_, let strokes) = event {
                realDuration = Double(strokes.map { $0.duration }.max() ?? 0)
            }
            if let end = lastEnd {
                let gap = time - end
                if gap > Self.sessionGap {
                    play += Self.pickupPause
                    sessions.append(Session(id: sessions.count, startReal: time, endReal: time, startPlay: play, endPlay: play))
                } else {
                    play += min(max(gap, 0), Self.idleCap)
                }
            } else {
                sessions.append(Session(id: 0, startReal: time, endReal: time, startPlay: play, endPlay: play))
            }
            let duration = max(0.05, realDuration)
            items.append(Item(start: play, duration: duration, event: event, realTime: time))
            play += duration
            lastEnd = max(lastEnd ?? time, time + realDuration)
            sessions[sessions.count - 1].endReal = lastEnd ?? time
            sessions[sessions.count - 1].endPlay = play
        }

        self.items = items
        self.sessions = sessions
        self.total = max(play, 0.1)
        self.activeSeconds = session.activity.seconds(for: pageID)

        if let inputs = session.thumbnailInputs(pageID: pageID) {
            pageSize = inputs.pageSize
            background = NoteExporter.thumbnail(page: inputs.page, strokes: [], objects: inputs.objects,
                                                paths: session.paths, width: min(1100, inputs.pageSize.width * 1.6))
        } else {
            pageSize = CGSize(width: 612, height: 792)
            background = nil
        }
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.pause() })
        observers.append(center.addObserver(forName: EnergyPolicy.didChange, object: nil, queue: .main) { [weak self] _ in self?.configureFrameRate() })
    }

    deinit {
        link?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Playback

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        if position >= total { position = 0 }
        isPlaying = true
        lastTick = 0
        link?.invalidate()
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link = displayLink
        configureFrameRate()
        displayLink.add(to: .main, forMode: .common)
    }

    private func configureFrameRate() {
        let rate: Float = EnergyPolicy.shared.snapshot.reduceEffects ? 15 : 30
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: rate, preferred: rate)
    }

    func pause() {
        isPlaying = false
        link?.invalidate()
        link = nil
    }

    func jump(toSession session: Session) {
        position = session.startPlay
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lastTick == 0 {
            lastTick = link.timestamp
            return
        }
        let dt = link.timestamp - lastTick
        lastTick = link.timestamp
        // "Picked up again" cards play at normal speed so you can read them.
        let rate = pickup != nil ? 1 : speed
        position = min(total, position + dt * rate)
        if position >= total {
            pause()
            onFinish?()
        }
    }

    // MARK: What's on screen

    /// The real date & time the replay has reached.
    var currentDate: Date? {
        guard let item = items.last(where: { $0.start <= position }) ?? items.first else { return nil }
        let offset = max(0, min(position - item.start, item.duration))
        return Date(timeIntervalSinceReferenceDate: item.realTime + offset)
    }

    /// When inside the break between two sessions: the session about to start and how long the break was.
    var pickup: (date: Date, gap: Double)? {
        for index in sessions.indices.dropFirst() {
            let previous = sessions[index - 1]
            let next = sessions[index]
            if position >= next.startPlay - Self.pickupPause && position < next.startPlay {
                return (Date(timeIntervalSinceReferenceDate: next.startReal), next.startReal - previous.endReal)
            }
        }
        return nil
    }

    static func describeGap(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        let mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days) d \(hours) h later" : "\(days) d later" }
        if hours > 0 { return "\(hours) h \(mins) min later" }
        return "\(mins) min later"
    }
}

// MARK: - Canvas

final class ReplayCanvasView: UIView {
    private let imageView = UIImageView()
    private let content = CALayer()
    private let highlights = CALayer()
    private let inks = CALayer()
    private var layers: [UUID: CAShapeLayer] = [:]
    private var applied = 0
    private var lastPosition = -1.0
    private var pageSize = CGSize(width: 612, height: 792)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        layer.addSublayer(content)
        content.addSublayer(highlights)
        content.addSublayer(inks)
        content.anchorPoint = .zero
        layer.cornerRadius = 4
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(background: UIImage?, pageSize: CGSize) {
        self.pageSize = pageSize
        imageView.image = background
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        let scale = bounds.width / max(pageSize.width, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.bounds = CGRect(origin: .zero, size: pageSize)
        content.position = .zero
        content.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    func render(position: Double, items: [ReplayPlayer.Item]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if position < lastPosition {
            reset()
        }
        lastPosition = position

        while applied < items.count, items[applied].start + items[applied].duration <= position {
            apply(items[applied].event, progress: 1)
            applied += 1
        }
        if applied < items.count, items[applied].start <= position {
            let item = items[applied]
            apply(item.event, progress: (position - item.start) / item.duration)
        }
    }

    private func reset() {
        for layer in layers.values { layer.removeFromSuperlayer() }
        layers.removeAll()
        applied = 0
    }

    private func apply(_ event: HistoryEvent, progress: Double) {
        switch event {
        case .snapshot(_, let strokes):
            guard progress >= 1 else { return }
            for layer in layers.values { layer.removeFromSuperlayer() }
            layers.removeAll()
            for stroke in strokes { show(stroke, progress: 1) }
        case .add(_, let strokes):
            for stroke in strokes { show(stroke, progress: progress) }
        case .remove(_, let ids):
            guard progress >= 1 else { return }
            for id in ids {
                layers[id]?.removeFromSuperlayer()
                layers[id] = nil
            }
        }
    }

    private func show(_ stroke: InkStroke, progress: Double) {
        let layer: CAShapeLayer
        if let existing = layers[stroke.id] {
            layer = existing
        } else {
            layer = CAShapeLayer()
            layer.fillColor = stroke.uiColor.cgColor
            layer.contentsScale = UIScreen.main.scale * 2
            (stroke.kind == .highlighter ? highlights : inks).addSublayer(layer)
            layers[stroke.id] = layer
        }
        let count = max(1, min(stroke.points.count, Int((Double(stroke.points.count) * progress).rounded(.up))))
        let points = count >= stroke.points.count ? stroke.points : Array(stroke.points.prefix(count))
        layer.path = InkGeometry.path(points: points, kind: stroke.kind, style: stroke.style, width: stroke.width)
    }
}

struct ReplayCanvas: UIViewRepresentable {
    @ObservedObject var player: ReplayPlayer

    func makeUIView(context: Context) -> ReplayCanvasView {
        let view = ReplayCanvasView()
        view.configure(background: player.background, pageSize: player.pageSize)
        return view
    }

    func updateUIView(_ view: ReplayCanvasView, context: Context) {
        view.render(position: player.position, items: player.items)
    }
}

// MARK: - Screen

/// Replays of the note's pages: swipe the page, use the arrows or tap a page number to move
/// between them.
struct ReplayView: View {
    let session: NoteSession
    @State private var index: Int
    @State private var speed: Double = 20
    @State private var forward = true
    /// Plays every page you wrote on, one after another, in the order you wrote them.
    @State private var wholeNote: Bool
    /// The pages you wrote on, in the order you first wrote on them.
    private let order: [Int]
    @Environment(\.dismiss) private var dismiss

    init(session: NoteSession, pageID: UUID, wholeNote: Bool = false) {
        self.session = session
        _index = State(initialValue: session.meta.pages.firstIndex { $0.id == pageID } ?? 0)
        _wholeNote = State(initialValue: wholeNote)
        order = session.writingOrder()
    }

    private var pages: [PageInfo] { session.meta.pages }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.06, green: 0.08, blue: 0.16), Color(red: 0.11, green: 0.13, blue: 0.27)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ZStack {
                    if index < pages.count {
                        ReplayPageView(
                            session: session,
                            pageID: pages[index].id,
                            pageNumber: index + 1,
                            pageCount: pages.count,
                            speed: $speed,
                            go: { go(to: index + $0) },
                            close: { dismiss() },
                            finished: { if wholeNote { nextInOrder() } }
                        )
                        .id(pages[index].id)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading),
                            removal: .move(edge: forward ? .leading : .trailing)
                        ).combined(with: .opacity))
                    }
                }
                .clipped()
                if pages.count > 1 {
                    HStack(spacing: 12) {
                        wholeNoteToggle
                        pageStrip
                    }
                }
            }
            .padding(24)
        }
    }

    /// Whole note: on to the next page you wrote on (after this one in writing order).
    private func nextInOrder() {
        guard let position = order.firstIndex(of: index) else {
            if let first = order.first(where: { $0 > index }) { go(to: first) }
            return
        }
        if position + 1 < order.count { go(to: order[position + 1]) }
    }

    private var wholeNoteToggle: some View {
        Button {
            wholeNote.toggle()
        } label: {
            Label(wholeNote ? "Whole note · \((order.firstIndex(of: index) ?? 0) + 1) of \(order.count)" : "Whole note",
                  systemImage: "play.square.stack")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(wholeNote ? .black : .white)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Capsule().fill(wholeNote ? Color.white : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Replay the whole note")
        .accessibilityAddTraits(wholeNote ? .isSelected : [])
    }

    private func go(to target: Int) {
        guard target >= 0, target < pages.count, target != index else { return }
        forward = target > index
        // Let the slide direction settle before the page changes.
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.3)) { index = target }
        }
    }

    private var pageStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(pages.indices, id: \.self) { i in
                        Button {
                            go(to: i)
                        } label: {
                            Text("\(i + 1)")
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundColor(i == index ? .black : .white)
                                .frame(minWidth: 38, minHeight: 32)
                                .background(Capsule().fill(i == index ? Color.white : Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Replay page \(i + 1)")
                        .id(i)
                    }
                }
                .padding(.horizontal, 2)
            }
            .onAppear { proxy.scrollTo(index, anchor: .center) }
            .onChange(of: index) { i in
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(i, anchor: .center) }
            }
        }
        .frame(height: 34)
    }
}

/// One page's replay.
private struct ReplayPageView: View {
    @StateObject private var player: ReplayPlayer
    let pageNumber: Int
    let pageCount: Int
    @Binding var speed: Double
    let go: (Int) -> Void
    let close: () -> Void
    let finished: () -> Void

    init(session: NoteSession, pageID: UUID, pageNumber: Int, pageCount: Int,
         speed: Binding<Double>, go: @escaping (Int) -> Void, close: @escaping () -> Void,
         finished: @escaping () -> Void) {
        _player = StateObject(wrappedValue: ReplayPlayer(session: session, pageID: pageID))
        self.pageNumber = pageNumber
        self.pageCount = pageCount
        _speed = speed
        self.go = go
        self.close = close
        self.finished = finished
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM · HH:mm"
        return formatter
    }()

    private static let longDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM 'at' HH:mm"
        return formatter
    }()

    var body: some View {
        VStack(spacing: 18) {
            header
            HStack(spacing: 14) {
                arrow(-1)
                if player.items.isEmpty {
                    Text("Nothing has been written on this page yet.")
                        .foregroundColor(.white.opacity(0.7))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    stage
                }
                arrow(1)
            }
            .contentShape(Rectangle())
            .gesture(swipe)
            if !player.items.isEmpty {
                timeline
                controls
                sessionChips
            }
        }
        .onAppear {
            player.speed = speed
            player.onFinish = finished
            if !player.items.isEmpty {
                player.play()
            } else {
                // Nothing to play here: the whole-note replay moves on.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { finished() }
            }
        }
        .onDisappear { player.pause() }
    }

    /// Swipe left for the next page, right for the previous one.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > 60, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                go(dx < 0 ? 1 : -1)
            }
    }

    private func arrow(_ step: Int) -> some View {
        let enabled = step < 0 ? pageNumber > 1 : pageNumber < pageCount
        return Button {
            go(step)
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.2)
        .disabled(!enabled)
        .accessibilityLabel(step < 0 ? "Previous page" : "Next page")
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Page \(pageNumber) of \(pageCount) · Replay")
                    .font(.system(size: 26, weight: .bold, design: .serif))
                    .foregroundColor(.white)
                HStack(spacing: 8) {
                    chip("clock", ActivityStore.format(player.activeSeconds) + " on this page")
                    chip("square.stack", player.sessions.count == 1 ? "1 session" : "\(player.sessions.count) sessions")
                    if let first = player.sessions.first {
                        chip("calendar", "Started " + Self.clock.string(from: Date(timeIntervalSinceReferenceDate: first.startReal)))
                    }
                }
            }
            Spacer()
            Button {
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.12)))
    }

    private var stage: some View {
        GeometryReader { proxy in
            let aspect = player.pageSize.width / max(player.pageSize.height, 1)
            let height = min(proxy.size.height, proxy.size.width / aspect)
            let width = height * aspect
            ZStack(alignment: .top) {
                ReplayCanvas(player: player)
                    .frame(width: width, height: height)
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 10)

                if let date = player.currentDate {
                    Text(Self.clock.string(from: date))
                        .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .padding(.top, 12)
                }

                if let pickup = player.pickup {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.forward.circle.fill")
                            .font(.system(size: 34))
                            .foregroundColor(Theme.accent)
                        Text("Picked up again")
                            .font(.caption.weight(.heavy))
                            .tracking(1.2)
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                        Text(Self.longDate.string(from: pickup.date))
                            .font(.system(size: 22, weight: .bold, design: .serif))
                        Text(ReplayPlayer.describeGap(pickup.gap))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(24)
                    .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.regularMaterial))
                    .frame(maxHeight: .infinity)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: player.pickup != nil)
        }
    }

    private var timeline: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 10)
                ForEach(player.sessions) { session in
                    let x = width * session.startPlay / player.total
                    let w = max(4, width * (session.endPlay - session.startPlay) / player.total)
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.accent, Color(red: 0.55, green: 0.4, blue: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: w, height: 10)
                        .offset(x: x)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: 22, height: 22)
                    .shadow(radius: 4)
                    .offset(x: width * player.position / player.total - 11)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        player.pause()
                        player.position = max(0, min(player.total, Double(value.location.x / width) * player.total))
                    }
            )
        }
        .frame(height: 24)
    }

    private var controls: some View {
        HStack(spacing: 18) {
            Button {
                player.position = 0
                player.play()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.8))
            }
            Button {
                player.togglePlay()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(LinearGradient(colors: [Theme.accent, Color(red: 0.5, green: 0.36, blue: 0.98)],
                                                            startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .shadow(color: Theme.accent.opacity(0.5), radius: 14, y: 6)
            }
            HStack(spacing: 6) {
                ForEach([5.0, 20, 60, 240], id: \.self) { value in
                    Button("\(Int(value))×") {
                        player.speed = value
                        speed = value
                    }
                        .font(.footnote.weight(.bold))
                        .foregroundColor(player.speed == value ? .black : .white)
                        .frame(width: 46, height: 30)
                        .background(Capsule().fill(player.speed == value ? Color.white : Color.white.opacity(0.12)))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var sessionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(player.sessions) { session in
                    let start = Date(timeIntervalSinceReferenceDate: session.startReal)
                    let end = Date(timeIntervalSinceReferenceDate: session.endReal)
                    Button {
                        player.jump(toSession: session)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Self.clock.string(from: start))
                                .font(.caption.weight(.bold))
                            Text("until \(end.formatted(date: .omitted, time: .shortened)) · \(ActivityStore.format(session.endReal - session.startReal))")
                                .font(.caption2)
                                .opacity(0.75)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(player.position >= session.startPlay && player.position <= session.endPlay
                                      ? Theme.accent.opacity(0.55) : Color.white.opacity(0.10))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
