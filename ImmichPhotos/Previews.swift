import AVFoundation
import Photos
import SwiftUI

/// What a held photo or video shows above its menu. Videos play, without sound.
struct ItemPreview: View {
    let item: LibraryItem
    let client: ImmichClient
    /// Lower where the menu under it is long.
    var tallest: CGFloat = 440
    var open: (() -> Void)?

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?

    var body: some View {
        let width = min(360, tallest * item.aspect)
        Thumbnail(item: item, client: client, pixels: 1200, aspect: item.aspect)
            .overlay { if let player { PlayerSurface(player: player) } }
            .frame(width: width, height: width / item.aspect)
            .background { if let open { TapOpens(action: open) } }
            .task { if item.isVideo { await play() } }
            .onDisappear { player?.pause() }
    }

    private func play() async {
        let video: AVPlayerItem?
        switch item.source {
        case .device(let asset):
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            video = await withCheckedContinuation { done in
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    done.resume(returning: item)
                }
            }
        case .server(let id):
            video = AVPlayerItem(asset: client.video(id: id))
        }
        guard let video, !Task.isCancelled else { return }
        // Leaves other apps' music alone.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        let queue = AVQueuePlayer()
        queue.isMuted = true
        looper = AVPlayerLooper(player: queue, templateItem: video)
        player = queue
        queue.play()
    }
}

/// An album cover fetched straight from Immich.
struct ServerCover: View {
    let id: String
    let client: ImmichClient
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .task(id: id) {
            if let data = try? await client.thumbnail(id: id, size: "preview") { image = UIImage(data: data) }
        }
    }
}
