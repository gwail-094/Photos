import SwiftUI

/// Press and hold, then drag. Holding first leaves ordinary swipes to scrolling. While the finger
/// rests near the top or bottom, the scroll view underneath scrolls by itself.
struct HoldAndDrag: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// Called with the finger's position on screen, and again as the content scrolls under it.
    let changed: (CGPoint) -> Void
    let ended: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> AutoScroller { AutoScroller() }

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
        let scroller = context.coordinator
        scroller.changed = changed
        switch recognizer.state {
        case .began:
            let point = recognizer.location(in: nil)
            changed(point)
            scroller.start(under: recognizer.view?.window, at: point)
        case .changed:
            let point = recognizer.location(in: nil)
            scroller.finger = point
            changed(point)
        case .ended, .cancelled, .failed:
            scroller.stop()
            ended()
        default: break
        }
    }
}

/// Moves the scroll view's offset itself, once a frame. Asking SwiftUI to scroll instead fought
/// with the place it was already holding, such as the bottom of the library.
@MainActor
final class AutoScroller: NSObject {
    var finger = CGPoint.zero
    var changed: (CGPoint) -> Void = { _ in }
    private weak var scrollView: UIScrollView?
    private var link: CADisplayLink?

    /// How far in from the bars the scrolling starts, and its top speed in points a second.
    private let zone: CGFloat = 90
    private let speed: CGFloat = 1100

    func start(under window: UIWindow?, at point: CGPoint) {
        stop()
        finger = point
        var view = window?.hitTest(point, with: nil)
        while let candidate = view, !isScrollable(candidate) { view = candidate.superview }
        guard let found = view as? UIScrollView else { return }
        scrollView = found
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func isScrollable(_ view: UIView) -> Bool {
        guard let scroll = view as? UIScrollView else { return false }
        return scroll.contentSize.height > scroll.bounds.height
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, scrollView.window != nil else { return stop() }
        let frame = scrollView.convert(scrollView.bounds, to: nil)
        let inset = scrollView.adjustedContentInset
        // How far into either zone the finger is, from -1 at the top to 1 at the bottom.
        let top = frame.minY + inset.top + zone, bottom = frame.maxY - inset.bottom - zone
        let depth = finger.y < top ? max((finger.y - top) / zone, -1) : max(min((finger.y - bottom) / zone, 1), 0)
        guard depth != 0 else { return }
        let highest = -inset.top
        let lowest = max(scrollView.contentSize.height - scrollView.bounds.height + inset.bottom, highest)
        // Gentle at the edge of a zone, quicker the further in.
        let distance = depth * abs(depth) * speed * CGFloat(link.targetTimestamp - link.timestamp)
        let offset = min(max(scrollView.contentOffset.y + distance, highest), lowest)
        guard offset != scrollView.contentOffset.y else { return }
        scrollView.contentOffset.y = offset
        changed(finger)
    }
}
