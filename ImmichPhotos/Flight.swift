import UIKit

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
