import SwiftUI
import UIKit

/// Opens what a context menu has lifted when it is tapped. SwiftUI only closes the menu,
/// so this watches the window for a tap that lands on the preview.
struct TapOpens: UIViewRepresentable {
    let action: () -> Void

    func makeUIView(context: Context) -> Spot { Spot() }

    func updateUIView(_ spot: Spot, context: Context) {
        // The menu has to be gone before anything can be presented.
        spot.action = { Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            action()
        } }
    }

    final class Spot: UIView, UIGestureRecognizerDelegate {
        var action: () -> Void = {}
        private lazy var tap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            return tap
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            window?.addGestureRecognizer(tap)
        }

        @objc private func tapped() { action() }

        /// The lifted card is a system view the size of this one, drawn somewhere else, so a
        /// touch counts by what it lands on and not by where this view is.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            sequence(first: touch.view, next: { $0?.superview }).contains { view in
                guard let size = view?.bounds.size else { return false }
                return abs(size.width - bounds.width) < 1 && abs(size.height - bounds.height) < 1
            }
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
