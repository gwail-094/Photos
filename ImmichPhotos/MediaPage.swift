import AVKit
import Photos
import SwiftUI

/// One full-screen photo or video.
struct MediaPage: View {
    let item: LibraryItem
    let client: ImmichClient
    let isCurrent: Bool
    let onTap: () -> Void
    let onZoom: () -> Void

    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if item.isVideo {
                if let player {
                    VideoPlayer(player: player)
                        .padding(.top, 125)
                        .padding(.bottom, 180)
                } else {
                    ProgressView()
                }
            } else if let image {
                ZoomableImage(image: image, onTap: onTap, onZoom: onZoom)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await load() }
        .onChange(of: isCurrent) { _, current in
            if !current { player?.pause() }
        }
        .onDisappear { player?.pause() }
    }

    private func load() async {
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
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .highQualityFormat
                image = await withCheckedContinuation { done in
                    PHImageManager.default().requestImage(
                        for: asset, targetSize: CGSize(width: 2500, height: 2500),
                        contentMode: .aspectFit, options: options
                    ) { image, _ in done.resume(returning: image) }
                }
            }
        case .server(let id):
            if item.isVideo {
                player = AVPlayer(playerItem: AVPlayerItem(asset: client.video(id: id)))
            } else if let data = try? await client.thumbnail(id: id, size: "preview") {
                image = UIImage(data: data)
            }
        }
    }
}

/// Pinch and double-tap zoom, using UIScrollView so paging still works when zoomed out.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let onTap: () -> Void
    let onZoom: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.onZoom = onZoom
        view.imageView.image = image
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let imageView = UIImageView()
        var onTap: () -> Void = {}
        var onZoom: () -> Void = {}
        private var laidOut = CGSize.zero

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 6
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)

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
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }

        // At 1x there is nothing to pan, so leave drags to the pager and swipe-to-close.
        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture === panGestureRecognizer && zoomScale <= 1 { return false }
            return super.gestureRecognizerShouldBegin(gesture)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        // Get the bars out of the way while looking closely.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { onZoom() }

        @objc private func singleTapped() { onTap() }

        @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                onZoom()
                let point = tap.location(in: imageView)
                let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
        }
    }
}
