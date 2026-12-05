import Foundation

/// Keeps the wide grid's scroll position across a Category Details visit.
/// The inspector can narrow the grid to one month, whose pinned header is
/// shorter than several months'. The rows may then all fit, which pulls the
/// grid toward the top, and the taller header coming back does not undo that.
struct BudgetGridScrollRetention {
    struct Sample: Equatable {
        /// Distance scrolled from the resting top, below the pinned header.
        var position: CGFloat = 0
        var maximum: CGFloat = 0
    }

    private enum Phase: Equatable {
        case following(CGFloat)
        case held(CGFloat)
        case restoring(CGFloat)
        case released
    }

    private var phase = Phase.following(0)

    /// Returns the position to scroll back to, once the grid can reach it again.
    mutating func update(_ sample: Sample, showsDetails: Bool) -> CGFloat? {
        if showsDetails {
            switch phase {
            case .following(let position), .restoring(let position): phase = .held(position)
            case .held, .released: break
            }
            return nil
        }
        switch phase {
        case .following, .released:
            // A rubber-band overscroll is not a position the grid can return to.
            phase = .following(min(max(sample.position, 0), sample.maximum))
            return nil
        case .held(let position), .restoring(let position):
            guard sample.maximum >= position - 0.5 else {
                phase = .restoring(position)
                return nil
            }
            phase = .following(position)
            return abs(sample.position - position) > 0.5 ? position : nil
        }
    }

    /// Dragging the grid or changing its rows makes the old position obsolete.
    mutating func release() {
        phase = .released
    }
}
