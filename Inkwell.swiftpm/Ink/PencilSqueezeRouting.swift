/// Routes one Pencil squeeze without changing tools while selected ink is being copied.
enum PencilSqueezePhase: Equatable {
    case began, ended, cancelled
}

enum PencilSqueezeAction: Equatable {
    case duplicateSelection
    case eraser(PencilSqueezePhase)
    case none
}

struct PencilSqueezeRouter {
    private enum Active { case none, duplicate, eraser }
    private var active: Active = .none

    mutating func handle(_ phase: PencilSqueezePhase, hasSelection: Bool) -> PencilSqueezeAction {
        switch phase {
        case .began:
            if hasSelection {
                active = .duplicate
                return .duplicateSelection
            }
            active = .eraser
            return .eraser(.began)
        case .ended, .cancelled:
            let previous = active
            active = .none
            switch previous {
            case .duplicate: return .none
            case .eraser: return .eraser(phase)
            case .none:
                // Some iPadOS deliveries omit the beginning of a squeeze.
                return hasSelection ? .duplicateSelection : .eraser(phase)
            }
        }
    }

    mutating func reset() { active = .none }
}
