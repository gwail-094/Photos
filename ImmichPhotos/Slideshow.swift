import AVFoundation
import Photos
import SwiftUI

/// What a slideshow is to play.
struct SlideshowRequest: Identifiable {
    let id = UUID()
    let items: [LibraryItem]
    var start: String?
    /// Written over the first picture.
    var title: String?
}

extension View {
    func slideshow(_ request: Binding<SlideshowRequest?>, store: LibraryStore, client: ImmichClient) -> some View {
        fullScreenCover(item: request) { SlideshowView(request: $0, store: store, client: client) }
    }
}

/// A picture big enough to fill the screen.
enum SlidePicture {
    @MainActor
    static func load(_ item: LibraryItem, client: ImmichClient) async -> UIImage? {
        if let new = Thumbnail.edited[item.id] { return new }
        switch item.source {
        case .device(let asset):
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            let image: UIImage? = await withCheckedContinuation { done in
                PHImageManager.default().requestImage(
                    for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: options
                ) { image, _ in done.resume(returning: image) }
            }
            return await image?.byPreparingForDisplay()
        case .server(let id):
            guard let data = try? await client.thumbnail(id: id, size: "preview") else { return nil }
            return await UIImage(data: data)?.byPreparingForDisplay()
        }
    }
}

/// The photos one after another, full screen, dissolving into each other.
/// A tap brings up the controls.
struct SlideshowView: View {
    let store: LibraryStore
    let client: ImmichClient
    let items: [LibraryItem]
    let title: String?

    private struct Slide: Identifiable {
        let id: Int
        let item: LibraryItem
        let image: UIImage
        var player: AVPlayer?
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage("slideshowSeconds") private var seconds = 3
    @AppStorage("slideshowRepeat") private var repeats = true
    @State private var index: Int
    @State private var turn = 0
    @State private var slides: [Slide] = []
    @State private var paused = false
    @State private var muted = false
    @State private var chrome = false
    @State private var grid = false
    @State private var favorites: [String: Bool] = [:]
    @State private var exporter = Exporter()
    @State private var music = SlideshowMusic()

    init(request: SlideshowRequest, store: LibraryStore, client: ImmichClient) {
        self.store = store
        self.client = client
        items = request.items
        title = request.title
        _index = State(initialValue: request.items.firstIndex { $0.id == request.start } ?? 0)
    }

    private var item: LibraryItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        ZStack {
            Color.black
            ForEach(slides) { slide in
                picture(slide)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { chrome.toggle() } }
        .overlay {
            if chrome {
                // So that the controls can be read over a bright picture.
                VStack {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 170)
                    Spacer()
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 220)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
                controls.transition(.opacity)
            }
        }
        .overlay { if slides.isEmpty { ProgressView() } }
        .overlay { if grid { numbered.transition(.opacity) } }
        .statusBarHidden(!chrome && !grid)
        .preferredColorScheme(.dark)
        .sharing(exporter)
        .sheet(isPresented: $music.picking) { SongPicker { music.use($0) }.ignoresSafeArea() }
        .alert("No Access to Music", isPresented: $music.refused) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow iPhoto to use your music library to add a song.")
        }
        .onAppear { music.restore() }
        // The song moves and stops with the show.
        .onChange(of: "\(moving) \(muted) \(music.song?.persistentID ?? 0)", initial: true) {
            music.run(moving && !muted)
            slides.last?.player?.isMuted = silent
        }
        .task(id: index) { await show() }
        // Moves on by itself. A video says when it is over.
        .task(id: "\(slides.last?.id ?? -1) \(paused) \(grid) \(music.picking) \(seconds)") {
            guard let slide = slides.last, !paused, !grid, !music.picking else {
                slides.last?.player?.pause()
                return
            }
            if let player = slide.player, let playing = player.currentItem {
                player.isMuted = silent
                player.play()
                for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification,
                                                                        object: playing).map({ _ in true }) {
                    break
                }
            } else {
                try? await Task.sleep(for: .seconds(seconds))
            }
            if !Task.isCancelled { advance() }
        }
        // The screen stays on only while the show is moving.
        .onChange(of: paused || grid, initial: true) { _, still in
            UIApplication.shared.isIdleTimerDisabled = !still
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            for slide in slides { slide.player?.pause() }
            music.stop()
        }
    }

    /// The show is running, not paused or set aside.
    private var moving: Bool { !paused && !grid && !music.picking && !slides.isEmpty }
    /// With a song on, videos play without their own sound.
    private var silent: Bool { muted || music.song != nil }

    private func advance() {
        if index + 1 < items.count {
            index += 1
        } else if repeats && items.count > 1 {
            index = 0
        } else {
            paused = true
            withAnimation { chrome = true }
        }
    }

    /// Loads the picture at the current place, then dissolves to it.
    private func show() async {
        guard let item else { return }
        guard let image = await SlidePicture.load(item, client: client) else {
            // One that can't be loaded is passed over.
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { advance() }
            return
        }
        var player: AVPlayer?
        if item.isVideo {
            switch item.source {
            case .server(let id):
                player = AVPlayer(playerItem: AVPlayerItem(asset: client.video(id: id)))
            case .device(let asset):
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                let playing: AVPlayerItem? = await withCheckedContinuation { done in
                    PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                        done.resume(returning: item)
                    }
                }
                if let playing { player = AVPlayer(playerItem: playing) }
            }
        }
        guard !Task.isCancelled else { return }
        for slide in slides { slide.player?.pause() }
        turn += 1
        slides = Array(slides.suffix(1))
        withAnimation(.easeInOut(duration: 1)) {
            slides.append(Slide(id: turn, item: item, image: image, player: player))
        }
    }

    /// The whole picture over a blur of itself.
    private func picture(_ slide: Slide) -> some View {
        Color.black
            .overlay {
                Image(uiImage: slide.image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 70, opaque: true)
                    .opacity(0.75)
            }
            .clipped()
            .overlay {
                Image(uiImage: slide.image)
                    .resizable()
                    .scaledToFit()
                    .overlay { if let player = slide.player { SlideVideo(player: player) } }
            }
            .overlay(alignment: .bottom) {
                if slide.id == 1, let title {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                        .shadow(radius: 8)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .padding(.bottom, 240)
                }
            }
    }

    // MARK: Controls

    private var controls: some View {
        VStack {
            HStack(spacing: 10) {
                circle("chevron.backward", "Back") { dismiss() }
                if let item {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.date.formatted(.dateTime.day().month(.abbreviated).year())).font(.headline)
                        if let title {
                            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Spacer()
                circle(muted ? "speaker.slash" : "speaker.wave.2", muted ? "Unmute" : "Mute") { muted.toggle() }
                more
            }
            .padding(.horizontal)
            Spacer()
            circle(paused ? "play.fill" : "pause.fill", paused ? "Play" : "Pause", size: 44) {
                // Play at the very end starts over.
                if paused && !repeats && index == items.count - 1 { index = 0 }
                paused.toggle()
                if !paused { slides.last?.player?.play() }
            }
            Spacer()
            strip
            HStack {
                Menu {
                    Picker("Time per Photo", selection: $seconds) {
                        ForEach([2, 3, 5, 8], id: \.self) { Text("\($0) Seconds").tag($0) }
                    }
                    .pickerStyle(.menu)
                    Toggle("Repeat", systemImage: "repeat", isOn: $repeats)
                    Section(music.song?.title ?? "Music") {
                        Button(music.song == nil ? "Choose Song" : "Change Song", systemImage: "music.note") {
                            music.choose()
                        }
                        if music.song != nil {
                            Button("No Music", systemImage: "speaker.slash") { music.use(nil) }
                        }
                    }
                } label: {
                    Text("Customize").frame(height: 30).padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
                Spacer()
                circle("square.grid.3x3.fill", "All Slides") { withAnimation { grid = true } }
            }
            .padding(.horizontal)
        }
        .tint(.white)
    }

    private var more: some View {
        let favorite = item.map { favorites[$0.id] ?? $0.isFavorite } ?? false
        return Menu {
            Button("Share", systemImage: "square.and.arrow.up") {
                paused = true
                if let item { exporter.share([item], client: client) }
            }
            Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
                guard let item else { return }
                Task {
                    if (try? await store.toggleFavorite(item)) != nil { favorites[item.id] = !favorite }
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("More")
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { at in
                        Thumbnail(item: items[at], client: client, pixels: 150, aspect: at == index ? 1 : 0.7)
                            .frame(width: at == index ? 44 : 30, height: 44)
                            .clipShape(.rect(cornerRadius: 5))
                            .padding(.horizontal, at == index ? 6 : 0)
                            .onTapGesture { index = at }
                            .id(at)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 44)
            .onAppear { reader.scrollTo(index, anchor: .center) }
            .onChange(of: index) { withAnimation { reader.scrollTo(index, anchor: .center) } }
        }
    }

    /// Every slide, numbered in the order it plays. Tapping one goes there.
    private var numbered: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                ForEach(items.indices, id: \.self) { at in
                    Thumbnail(item: items[at], client: client, pixels: 400, aspect: 0.75)
                        .overlay(alignment: .topLeading) {
                            Text("\(at + 1)").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                                .shadow(radius: 3).padding(6)
                        }
                        .onTapGesture {
                            index = at
                            withAnimation { grid = false }
                        }
                }
            }
        }
        .safeAreaBar(edge: .top) {
            HStack(spacing: 10) {
                circle("chevron.backward", "Back to Slideshow") { withAnimation { grid = false } }
                Text(title ?? "Slideshow").font(.title2.bold()).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal)
        }
        .background(.black)
    }

    private func circle(_ symbol: String, _ label: String, size: CGFloat = 30,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: size, height: size) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label)
    }
}

/// A video with no controls of its own, clear until its first frame is there.
private struct SlideVideo: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isUserInteractionEnabled = false
        (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
