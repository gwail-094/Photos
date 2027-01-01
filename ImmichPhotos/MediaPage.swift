import AVFoundation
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
        guard chrome else {
            // Zoom to Fill: only where little of the picture is lost to it.
            let grow = max(screen.width / full.width, screen.height / full.height)
            guard grow <= 1.2, Preference.isOn(Preference.zoomToFill) else { return full }
            return full.insetBy(dx: full.width * (1 - grow) / 2, dy: full.height * (1 - grow) / 2)
        }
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
    let playback: Playback
    /// Whether the bars are showing.
    let chrome: Bool
    /// Being flipped past in the thumbnail strip: the small picture will do.
    var passing = false
    /// The info panel has this page's video.
    var lent = false
    let onTap: () -> Void
    let onZoom: () -> Void
    var onZoomed: (Bool) -> Void = { _ in }

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var surface: PlayerSurface.Surface?
    @State private var hasOriginal = false
    @State private var zoomed = false
    /// The frame a paused video stands on, for Live Text.
    @State private var still: UIImage?

    /// Changes whenever a different frame comes to rest. Nil while the video moves.
    private var resting: Double? {
        guard item.isVideo, isCurrent, !passing, !lent, let player, playback.player === player,
              !playback.playing, !playback.scrubbing else { return nil }
        return playback.time
    }

    var body: some View {
        Group {
            if item.isVideo {
                video
            } else if let image = image ?? Thumbnail.cached(item.id) {
                ZoomableImage(image: image, chrome: chrome, reads: isCurrent && !passing,
                              onTap: onTap, onZoom: onZoom) { zoomed = $0; onZoomed($0) }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: passing) {
            if !passing {
                // Flipping past doesn't remake a video that is already there.
                if player == nil { await load() }
            } else if !item.isVideo && image == nil {
                let small = await Thumbnail.load(item, client: client)
                if image == nil { image = small }
            }
        }
        .onChange(of: image) { _, image in
            if let image { Sharp.keep(image, for: item.id) }
        }
        // The original is large, so only the photo being looked at gets it.
        .task(id: [isCurrent && !passing, zoomed]) {
            guard isCurrent && !passing && !item.isVideo else { return }
            // To save data, a photo from the server can wait until it is zoomed into.
            if !item.isOnDevice && !zoomed && !Preference.isOn(Preference.originals) { return }
            // Not for photos that are only swiped past.
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await loadOriginal() }
        }
        // Only the page being looked at plays.
        .onChange(of: [isCurrent, player != nil], initial: true) {
            guard let player else { return }
            if surface == nil { surface = PlayerSurface.surface(for: player) }
            if isCurrent {
                playback.attach(player, playing: Preference.isOn(Preference.autoPlay))
                playback.surface = surface
            } else {
                playback.detach(player)
            }
        }
        .onDisappear { if let player { playback.detach(player) } }
    }

    /// Placed and zoomed like a photo, with the thumbnail underneath until the first frame is there.
    private var video: some View {
        ZoomableVideo(poster: Sharp.picture(item.id), still: resting == nil ? nil : still, aspect: item.aspect,
                      surface: lent ? nil : surface, chrome: chrome,
                      onTap: onTap, onZoom: onZoom) { zoomed = $0; onZoomed($0) }
        .task(id: resting) {
            still = nil
            guard let time = resting, let asset = player?.currentItem?.asset else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let frame = try? await VideoEdit.frame(of: asset, at: time),
                  !Task.isCancelled else { return }
            still = EditSource.picture(frame)
        }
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

/// A video that zooms like a photo. A paused one shows its frame, where text can be picked up.
struct ZoomableVideo: UIViewRepresentable {
    let poster: UIImage?
    /// The frame the video is paused on.
    let still: UIImage?
    let aspect: CGFloat
    /// Nil while the info panel has the video.
    let surface: PlayerSurface.Surface?
    let chrome: Bool
    let onTap: () -> Void
    let onZoom: () -> Void
    let onZoomed: (Bool) -> Void

    func makeUIView(context: Context) -> ZoomableImage.ZoomView {
        let view = ZoomableImage.ZoomView()
        view.imageView.contentMode = .scaleAspectFill
        return view
    }

    func updateUIView(_ view: ZoomableImage.ZoomView, context: Context) {
        view.onTap = onTap
        view.onZoom = onZoom
        view.onZoomed = onZoomed
        view.aspect = aspect
        if view.chrome != chrome {
            view.chrome = chrome
            UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { view.placeImage() }
        }
        view.imageView.image = still ?? poster
        view.video.surface = surface
        view.video.isHidden = still != nil
        view.text.interaction.setSupplementaryInterfaceHidden(!chrome, animated: true)
        view.text.analyze(still)
    }
}

/// Pinch and double-tap zoom, using UIScrollView so paging still works when zoomed out.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let chrome: Bool
    /// Whether to look for text in it.
    var reads = false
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
        view.imageView.preferredImageDynamicRange = Preference.isOn(Preference.fullHDR) ? .high : .standard
        view.text.interaction.setSupplementaryInterfaceHidden(!chrome, animated: true)
        defer { view.text.analyze(reads ? image : nil) }
        guard view.imageView.image !== image else { return }
        defer { view.roundCorners() }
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
        let text = LiveText()
        /// A video plays on top of its picture.
        private(set) lazy var video: MovableSurface.Host = {
            let host = MovableSurface.Host(frame: imageView.bounds)
            host.isUserInteractionEnabled = false
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.addSubview(host)
            return host
        }()
        /// A video's own shape; its stand-in picture may be cut differently.
        var aspect: CGFloat?
        /// What zooms. The picture moves inside it when the bars come and go.
        private let canvas = UIView()
        var chrome = true
        var onTap: () -> Void = {}
        var onZoom: () -> Void = {}
        var onZoomed: (Bool) -> Void = { _ in }
        private var laidOut = CGSize.zero
        private var wasZoomed = false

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
            text.attach(to: imageView)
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
            let size = imageView.image?.size ?? .zero
            let shape = aspect ?? (size.height > 0 ? size.width / size.height : 0)
            guard shape > 0, laidOut != .zero else { return }
            imageView.frame = PhotoLayout.frame(aspect: shape, screen: laidOut, chrome: chrome)
            imageView.layoutIfNeeded()
            roundCorners()
        }

        /// Square while zoomed in.
        func roundCorners() {
            imageView.layer.cornerRadius = zoomScale > 1.01
                ? 0 : PhotoLayout.corner(of: imageView.frame, screen: laidOut, chrome: chrome)
        }

        // Told during the pinch, so the thumbnail strip goes as soon as the photo grows.
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            roundCorners()
            let zoomed = zoomScale > 1.01
            guard zoomed != wasZoomed else { return }
            wasZoomed = zoomed
            onZoomed(zoomed)
        }

        // At 1x there is nothing to pan, so leave drags to the pager and swipe-to-close.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === panGestureRecognizer && zoomScale <= 1 { return false }
            // Taps on text, or on the Live Text button, are theirs.
            if gesture is UITapGestureRecognizer && text.claims(gesture) { return false }
            return super.gestureRecognizerShouldBegin(gesture)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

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
