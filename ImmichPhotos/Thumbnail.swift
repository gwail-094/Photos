import Photos
import SwiftUI

private let cache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.totalCostLimit = 150_000_000
    return cache
}()

struct Thumbnail: View {
    let item: LibraryItem
    let client: ImmichClient
    /// Edge length in pixels.
    let pixels: CGFloat
    /// Show the whole picture instead of filling the square.
    var fit = false
    var aspect: CGFloat = 1

    @State private var image: UIImage?

    var body: some View {
        Color(fit ? .systemBackground : .secondarySystemBackground)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .contentShape(.rect)
            .task(id: "\(item.id)-\(Int(pixels))") { await load() }
    }

    private func load() async {
        let key = "\(item.id)-\(Int(pixels))" as NSString
        if let cached = cache.object(forKey: key) { image = cached; return }
        switch item.source {
        case .device(let asset):
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .opportunistic
            let size = CGSize(width: pixels, height: pixels)
            for await next in Self.images(for: asset, size: size, options: options) {
                image = next.image
                if !next.degraded { store(next.image, key) }
            }
        case .server(let id):
            let size = pixels > 500 ? "preview" : "thumbnail"
            guard let data = try? await client.thumbnail(id: id, size: size),
                  let loaded = await UIImage(data: data)?.byPreparingForDisplay() else { return }
            image = loaded
            store(loaded, key)
        }
    }

    private func store(_ image: UIImage, _ key: NSString) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        cache.setObject(image, forKey: key, cost: cost)
    }

    private static func images(for asset: PHAsset, size: CGSize, options: PHImageRequestOptions)
        -> AsyncStream<(image: UIImage, degraded: Bool)> {
        AsyncStream { stream in
            let request = PHImageManager.default().requestImage(
                for: asset, targetSize: size, contentMode: .aspectFill, options: options
            ) { image, info in
                let degraded = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                if let image { stream.yield((image, degraded)) }
                if !degraded { stream.finish() }
            }
            stream.onTermination = { _ in PHImageManager.default().cancelImageRequest(request) }
        }
    }
}
