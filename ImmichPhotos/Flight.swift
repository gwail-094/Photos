import SwiftUI

/// The sharpest picture shown lately of each photo, so that nothing turns blurry on the move.
@MainActor
enum Sharp {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 8
        return cache
    }()

    /// Keeps a screen-sized copy: moving a full original onto a new layer drops frames.
    static func keep(_ image: UIImage, for id: String) {
        let longest = max(image.size.width, image.size.height) * image.scale
        guard longest > 2000 else { return cache.setObject(image, forKey: id as NSString) }
        let factor = 2000 / longest * image.scale
        let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        Task {
            if let small = await image.byPreparingThumbnail(ofSize: size) { cache.setObject(small, forKey: id as NSString) }
        }
    }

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

/// Which photo is out of its place in the grid. Apart from the grid, so it isn't all redrawn.
@MainActor @Observable
final class Lifted {
    var id: String?
}

struct HiddenWhileLifted: ViewModifier {
    let lifted: Lifted
    let id: String

    func body(content: Content) -> some View {
        content.opacity(lifted.id == id ? 0 : 1)
    }
}
