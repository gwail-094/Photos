import SwiftUI

/// A drag that starts in one vertical direction. A SwiftUI drag gesture would take both, and
/// downward ones belong to the zoom transition for closing.
struct VerticalPull: UIGestureRecognizerRepresentable {
    var up = true
    var isEnabled: Bool
    let began: () -> Void
    /// How far the finger has moved that way.
    let moved: (CGFloat) -> Void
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
        let distance = sign * pan.translation(in: nil).y
        switch pan.state {
        case .began:
            began()
            moved(distance)
        case .changed: moved(distance)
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
