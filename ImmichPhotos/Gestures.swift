import SwiftUI
import UIKit

/// Keeps the swipe back working on pages that draw their own back button.
struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Finder { Finder() }
    func updateUIViewController(_ controller: Finder, context: Context) {}

    final class Finder: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let navigation = navigationController else { return }
            Allow.install(on: navigation)
        }
    }

    /// Lives as long as its navigation controller.
    final class Allow: NSObject, UIGestureRecognizerDelegate {
        private static var key = 0
        private weak var navigation: UINavigationController?

        static func install(on navigation: UINavigationController) {
            let allow = objc_getAssociatedObject(navigation, &key) as? Allow ?? Allow()
            allow.navigation = navigation
            objc_setAssociatedObject(navigation, &key, allow, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            for gesture in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer] {
                gesture?.delegate = allow
                gesture?.isEnabled = true
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let navigation, navigation.viewControllers.count > 1 else { return false }
            // The swipe from anywhere must clearly go sideways, to leave scrolling alone.
            guard gesture === navigation.interactiveContentPopGestureRecognizer,
                  let pan = gesture as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return speed.x > 0 && speed.x > abs(speed.y) * 1.5
        }
    }
}

private struct Room: Shape {
    var spare: CGFloat
    var animatableData: CGFloat {
        get { spare }
        set { spare = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -spare, dy: -spare))
    }
}

/// Folds its content away, changing height instead of just fading.
struct Collapsible<Content: View>: View {
    let closed: Bool
    @ViewBuilder var content: Content
    @State private var height: CGFloat?

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .opacity(closed ? 0 : 1)
            .frame(height: closed ? 0 : height, alignment: .top)
            // Open, there is room around it for a held card to grow into.
            .clipShape(Room(spare: closed ? 0 : 60))
            .allowsHitTesting(!closed)
            .accessibilityHidden(closed)
    }
}
