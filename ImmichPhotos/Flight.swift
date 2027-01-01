import SwiftUI

/// The sharpest picture shown lately of each photo, so that nothing turns blurry on the move.
@MainActor
enum Sharp {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 8
        return cache
    }()

    static func picture(_ id: String) -> UIImage? {
        Thumbnail.edited[id] ?? cache.object(forKey: id as NSString) ?? Thumbnail.cached(id)
    }
}

/// The photo travelling between its thumbnail and the screen. Only the picture moves, on a plain
/// Core Animation layer over the window, so it stays smooth however busy the app is.
@MainActor
final class Flight {
    static let duration = 0.3

    private let photo = UIImageView()
    /// Only the latest move reports back; an interrupted one stays quiet.
    private var move = 0

    var isUp: Bool { photo.superview != nil }

    init() {
        // Filling the frame makes a square thumbnail uncrop as the frame grows.
        photo.contentMode = .scaleAspectFill
        photo.clipsToBounds = true
        photo.layer.cornerCurve = .continuous
    }

    /// Puts the photo there at once.
    func lift(_ image: UIImage?, at frame: CGRect, radius: CGFloat) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        move += 1
        photo.layer.removeAllAnimations()
        photo.image = image
        photo.alpha = 1
        photo.frame = frame
        photo.layer.cornerRadius = radius
        window.addSubview(photo)
    }

    func fly(to frame: CGRect, radius: CGFloat, then done: @escaping () -> Void) {
        move += 1
        let this = move
        UIView.animate(springDuration: Self.duration, bounce: 0, initialSpringVelocity: 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.photo.frame = frame
            self.photo.layer.cornerRadius = radius
        } completion: { _ in
            if this == self.move { done() }
        }
    }

    /// Takes it away once what lies underneath has had a moment to draw.
    func land(fading: TimeInterval = 0.08) {
        move += 1
        let this = move
        UIView.animate(withDuration: fading, delay: 0.05, options: .allowUserInteraction) {
            self.photo.alpha = 0
        } completion: { _ in
            if this == self.move { self.photo.removeFromSuperview() }
        }
    }
}

/// The viewer animates itself, so presenting and dismissing it has no animation of its own.
@MainActor
func instantly(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}
