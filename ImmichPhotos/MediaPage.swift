import AVKit
import Photos
import SwiftUI

/// Where a photo sits on screen: between the bars while they show, filling the screen without them.
@MainActor
enum PhotoLayout {
    /// How round a photo's corners are while the bars show. One that reaches the screen's
    /// sides stays square; only one with room around it is rounded.
    static func corner(of frame: CGRect, screen: CGSize, chrome: Bool) -> CGFloat {
        chrome && frame.width < screen.width - 1 ? min(36, frame.width / 6) : 0
    }

    static var screenSize: CGSize {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.bounds.size ?? .zero
    }

    /// The space the bars take at the top and bottom, safe areas included.
    static var bars: (top: CGFloat, bottom: CGFloat) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let safe = window?.safeAreaInsets ?? .zero
        // Top bar 44; thumbnail strip 30, gap 14 and bottom bar 44; 8 of air each.
        return (safe.top + 52, safe.bottom + 96)
    }

    static func frame(aspect: CGFloat, screen: CGSize, chrome: Bool) -> CGRect {
        func fit(_ area: CGRect) -> CGRect {
            let width = min(area.width, area.height * aspect)
            return CGRect(x: area.midX - width / 2, y: area.midY - width / aspect / 2,
                          width: width, height: width / aspect)
        }
        let full = fit(CGRect(origin: .zero, size: screen))
        guard chrome else { return full }
        let free = CGRect(x: 0, y: bars.top, width: screen.width, height: screen.height - bars.top - bars.bottom)
        // A wide photo that clears the bars anyway stays centred on the screen.
        return full.minY >= free.minY && full.maxY <= free.maxY ? full : fit(free)
    }
}

/// One full-screen photo or video.
struct MediaPage: View {
    let item: LibraryItem
    let client: ImmichClient
    let isCurrent: Bool
    /// Whether the bars are showing.
    let chrome: Bool
    let onTap: () -> Void
    let onZoom: () -> Void
    var onZoomed: (Bool) -> Void = { _ in }

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var hasOriginal = false

    /// For the video player and its stand-in, which aren't placed by `frame`.
    private var corner: CGFloat {
        let screen = PhotoLayout.screenSize
        let frame = PhotoLayout.frame(aspect: item.aspect, screen: screen, chrome: chrome)
        return PhotoLayout.corner(of: frame, screen: screen, chrome: chrome)
    }

    var body: some View {
        Group {
            if item.isVideo {
                if let player {
                    VideoPlayer(player: player)
                        .aspectRatio(item.aspect, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: corner))
                        .padding(.top, chrome ? PhotoLayout.bars.top : 0)
                        .padding(.bottom, chrome ? PhotoLayout.bars.bottom : 0)
                } else if let small = Thumbnail.cached(item.id) {
                    Image(uiImage: small).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: corner))
                        .padding(.top, chrome ? PhotoLayout.bars.top : 0)
                        .padding(.bottom, chrome ? PhotoLayout.bars.bottom : 0)
                } else {
                    ProgressView()
                }
            } else if let image = image ?? Thumbnail.cached(item.id) {
                ZoomableImage(image: image, chrome: chrome, onTap: onTap, onZoom: onZoom, onZoomed: onZoomed)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await load() }
        .onChange(of: image) { _, image in
            if let image { Sharp.cache.setObject(image, forKey: item.id as NSString) }
        }
        // The original is large, so only the photo being looked at gets it.
        .task(id: isCurrent) {
            if isCurrent && !item.isVideo { await loadOriginal() }
        }
        .onChange(of: isCurrent) { _, current in
            if !current { player?.pause() }
        }
        .onDisappear { player?.pause() }
    }

    /// Full resolution, replacing the screen-sized picture.
    private func loadOriginal() async {
        guard !hasOriginal, Thumbnail.edited[item.id] == nil else { return }
        var original: UIImage?
        switch item.source {
        case .device(let asset):
            original = await request(asset, size: PHImageManagerMaximumSize)
        case .server(let id):
            if let data = try? await client.original(id: id) { original = UIImage(data: data) }
        }
        guard let original = await original?.byPreparingForDisplay(), !Task.isCancelled else { return }
        image = original
        hasOriginal = true
    }

    private func request(_ asset: PHAsset, size: CGSize) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: options) {
                image, _ in done.resume(returning: image)
            }
        }
    }

    private func load() async {
        if let new = Thumbnail.edited[item.id] {
            image = new
            return
        }
        switch item.source {
        case .device(let asset):
            if item.isVideo {
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                let playerItem: AVPlayerItem? = await withCheckedContinuation { done in
                    PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                        done.resume(returning: item)
                    }
                }
                if let playerItem { player = AVPlayer(playerItem: playerItem) }
            } else {
                let screen = await request(asset, size: CGSize(width: 1500, height: 1500))
                if !hasOriginal { image = screen }
            }
        case .server(let id):
            if item.isVideo {
                player = AVPlayer(playerItem: AVPlayerItem(asset: client.video(id: id)))
            } else if let data = try? await client.thumbnail(id: id, size: "preview") {
                let screen = await UIImage(data: data)?.byPreparingForDisplay()
                if !hasOriginal { image = screen }
            }
        }
    }
}

/// Pinch and double-tap zoom, using UIScrollView so paging still works when zoomed out.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let chrome: Bool
    let onTap: () -> Void
    let onZoom: () -> Void
    let onZoomed: (Bool) -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.onZoom = onZoom
        view.onZoomed = onZoomed
        if view.chrome != chrome {
            view.chrome = chrome
            UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { view.placeImage() }
        }
        guard view.imageView.image !== image else { return }
        // Cross-fade from the small picture to the sharper one.
        if view.imageView.image == nil {
            view.imageView.image = image
            view.placeImage()
        } else {
            UIView.transition(with: view.imageView, duration: 0.2,
                              options: [.transitionCrossDissolve, .allowUserInteraction]) {
                view.imageView.image = image
            }
        }
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let imageView = UIImageView()
        /// What zooms. The picture moves inside it when the bars come and go.
        private let canvas = UIView()
        var chrome = true
        var onTap: () -> Void = {}
        var onZoom: () -> Void = {}
        var onZoomed: (Bool) -> Void = { _ in }
        private var laidOut = CGSize.zero

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 6
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            imageView.layer.cornerCurve = .continuous
            canvas.addSubview(imageView)
            addSubview(canvas)

            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            double.numberOfTapsRequired = 2
            let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
            single.require(toFail: double)
            addGestureRecognizer(double)
            addGestureRecognizer(single)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Refit only when the screen size changes, not while zooming.
            guard bounds.size != laidOut else { return }
            laidOut = bounds.size
            zoomScale = 1
            canvas.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            placeImage()
        }

        func placeImage() {
            guard let size = imageView.image?.size, size.height > 0, laidOut != .zero else { return }
            imageView.frame = PhotoLayout.frame(aspect: size.width / size.height, screen: laidOut, chrome: chrome)
            imageView.layer.cornerRadius = PhotoLayout.corner(of: imageView.frame, screen: laidOut, chrome: chrome)
        }

        // At 1x there is nothing to pan, so leave drags to the pager and swipe-to-close.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === panGestureRecognizer && zoomScale <= 1 { return false }
            return super.gestureRecognizerShouldBegin(gesture)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            onZoomed(scale > 1.01)
        }

        // Get the bars out of the way while looking closely.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { onZoom() }

        @objc private func singleTapped() { onTap() }

        @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                onZoom()
                let point = tap.location(in: canvas)
                let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
        }
    }
}
