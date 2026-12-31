import SwiftUI

/// Press and hold, then drag. Holding first leaves ordinary swipes to scrolling.
struct HoldAndDrag: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// Called with the finger's position on screen.
    let changed: (CGPoint) -> Void
    let ended: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.25
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: changed(recognizer.location(in: nil))
        case .ended, .cancelled, .failed: ended()
        default: break
        }
    }
}
