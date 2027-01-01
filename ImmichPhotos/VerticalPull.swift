import SwiftUI

/// A drag that starts in one vertical direction, leaving sideways swipes to the pager.
struct VerticalPull: UIGestureRecognizerRepresentable {
    var up = true
    var isEnabled: Bool
    let began: () -> Void
    /// How far the finger is from where it went down.
    let moved: (CGSize) -> Void
    /// The distance and speed at the end, or nil if the system took the touch away.
    let ended: ((distance: CGFloat, speed: CGFloat)?) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(sign: up ? -1 : 1) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let sign = context.coordinator.sign
        let move = pan.translation(in: nil)
        let distance = sign * move.y
        switch pan.state {
        case .began:
            began()
            moved(CGSize(width: move.x, height: move.y))
        case .changed: moved(CGSize(width: move.x, height: move.y))
        case .ended: ended((distance, sign * pan.velocity(in: nil).y))
        case .cancelled, .failed: ended(nil)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let sign: CGFloat
        init(sign: CGFloat) { self.sign = sign }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            return sign * speed.y > 0 && abs(speed.y) > abs(speed.x)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
