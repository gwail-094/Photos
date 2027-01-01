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
    /// Draw whatever is already loaded straight away, without a blank frame first.
    var early = false

    @State private var image: UIImage?

    /// Pictures edited just now. Immich takes a moment to remake its own.
    static var edited: [String: UIImage] = [:]
    private static var revision = 0

    /// Drops every loaded picture, after one of them changed.
    static func reload() {
        cache.removeAllObjects()
        Sharp.cache.removeAllObjects()
        URLCache.shared.removeAllCachedResponses()
        revision += 1
    }

    /// The last picture loaded for an item, to animate with before anything bigger is ready.
    static func cached(_ id: String) -> UIImage? { edited[id] ?? cache.object(forKey: id as NSString) }

    /// The small picture, fetched if the grid hasn't loaded it yet.
    static func load(_ item: LibraryItem, client: ImmichClient) async -> UIImage? {
        if let image = cached(item.id) { return image }
        var image: UIImage?
        switch item.source {
        case .device(let asset):
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            image = await withCheckedContinuation { done in
                PHImageManager.default().requestImage(
                    for: asset, targetSize: CGSize(width: 500, height: 500), contentMode: .aspectFill, options: options
                ) { image, _ in done.resume(returning: image) }
            }
        case .server(let id):
            guard let data = try? await client.thumbnail(id: id) else { break }
            image = await UIImage(data: data)?.byPreparingForDisplay()
        }
        if let image { cache.setObject(image, forKey: item.id as NSString, cost: cost(of: image)) }
        return image
    }

    var body: some View {
        Color(fit ? .systemBackground : .secondarySystemBackground)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image = image ?? (early ? Self.cached(item.id) : nil) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .contentShape(.rect)
            .task(id: "\(item.id)-\(Int(pixels))-\(Self.revision)") { await load() }
    }

    private func load() async {
        if let new = Self.edited[item.id] {
            image = new
            return
        }
        let key = "\(item.id)-\(Int(pixels))" as NSString
        if let cached = cache.object(forKey: key) {
            image = cached
            store(cached, item.id as NSString)
            return
        }
        switch item.source {
        case .device(let asset):
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .opportunistic
            let size = CGSize(width: pixels, height: pixels)
            for await next in Self.images(for: asset, size: size, options: options) {
                image = next.image
                store(next.image, item.id as NSString)
                if !next.degraded { store(next.image, key) }
            }
        case .server(let id):
            let size = pixels > 500 ? "preview" : "thumbnail"
            guard let data = try? await client.thumbnail(id: id, size: size),
                  let loaded = await UIImage(data: data)?.byPreparingForDisplay() else { return }
            image = loaded
            store(loaded, key)
            store(loaded, item.id as NSString)
        }
    }

    private func store(_ image: UIImage, _ key: NSString) {
        // The strip's tiny pictures don't replace the sharper one a photo is animated with.
        if key as String == item.id, let old = cache.object(forKey: key),
           old.size.width * old.scale > image.size.width * image.scale { return }
        cache.setObject(image, forKey: key, cost: Self.cost(of: image))
    }

    /// Bytes a picture takes in memory, which is what the cache's limit counts.
    private static func cost(of image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale * 4)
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
