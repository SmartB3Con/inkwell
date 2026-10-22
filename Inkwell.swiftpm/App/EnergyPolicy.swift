import UIKit

/// Automatic maintenance can wait; saving notes and an explicit search must still work.
struct EnergyState: Equatable {
    var isActive: Bool
    var lowPower: Bool
    var hot: Bool
    var writing = false

    var reduceEffects: Bool { lowPower || hot }
    var allowsAutomaticWork: Bool { isActive && !reduceEffects && !writing }
    func allowsRecognition(urgent: Bool) -> Bool { isActive && (urgent || allowsAutomaticWork) }
}

/// Notification-driven, with a locked snapshot for worker queues. No battery polling.
final class EnergyPolicy {
    static let shared = EnergyPolicy()
    static let didChange = Notification.Name("InkwellEnergyPolicyDidChange")
    private let lock = NSLock()
    private var value: EnergyState
    private var observers: [NSObjectProtocol] = []
    private var quietWork: DispatchWorkItem?

    var snapshot: EnergyState {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    init() {
        let process = ProcessInfo.processInfo
        value = EnergyState(isActive: UIApplication.shared.applicationState != .background,
                            lowPower: process.isLowPowerModeEnabled,
                            hot: process.thermalState == .serious || process.thermalState == .critical)
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification,
                     UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self = self else { return }
                var state = self.snapshot
                if notification.name == UIApplication.willResignActiveNotification { state.isActive = false }
                if notification.name == UIApplication.didBecomeActiveNotification { state.isActive = true }
                state.lowPower = process.isLowPowerModeEnabled
                state.hot = process.thermalState == .serious || process.thermalState == .critical
                self.update(state)
            })
        }
    }

    deinit {
        quietWork?.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Wait for a two-second pause before resuming OCR, rather than competing between strokes.
    func setWriting(_ writing: Bool) {
        quietWork?.cancel()
        quietWork = nil
        if writing {
            var state = snapshot
            state.writing = true
            update(state)
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                var state = self.snapshot
                state.writing = false
                self.update(state)
            }
            quietWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
    }

    private func update(_ state: EnergyState) {
        lock.lock()
        let changed = value != state
        value = state
        lock.unlock()
        if changed { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}
