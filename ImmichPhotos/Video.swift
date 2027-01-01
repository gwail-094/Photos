import AVFoundation
import SwiftUI

/// The video being watched: what the bar underneath shows and controls.
@MainActor @Observable
final class Playback {
    /// The view showing the current video, for the info panel to borrow.
    var surface: PlayerSurface.Surface?
    private(set) var player: AVPlayer?
    private(set) var time = 0.0
    private(set) var duration = 0.0
    private(set) var playing = false
    /// Videos start silent, as in Photos.
    private(set) var muted = true
    var scrubbing = false {
        didSet {
            guard scrubbing != oldValue else { return }
            if scrubbing { player?.pause() } else if playing { player?.play() }
        }
    }
    /// The part to play, when a video is being trimmed.
    var range: ClosedRange<Double>?
    private(set) var subtitles: [AVMediaSelectionOption] = []
    private(set) var subtitle: AVMediaSelectionOption?
    private var group: AVMediaSelectionGroup?

    private var observer: Any?
    private var ending: NSObjectProtocol?
    private var seeking = false
    private var wanted: Double?

    private var start: Double { range?.lowerBound ?? 0 }
    private var end: Double { range?.upperBound ?? duration }

    func attach(_ new: AVPlayer, playing play: Bool = true) {
        guard new !== player else { return }
        detach()
        player = new
        new.isMuted = muted
        observer = new.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] now in
            MainActor.assumeIsolated { self?.tick(now.seconds) }
        }
        ending = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                        object: nil, queue: .main) { [weak self] note in
            let finished = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, finished === self.player?.currentItem else { return }
                // A part being trimmed goes round whatever the setting says.
                if self.range != nil || Preference.isOn(Preference.loop) {
                    self.loop()
                } else {
                    self.time = self.duration
                    self.pause()
                }
            }
        }
        if play { self.play() }
        Task {
            guard let asset = new.currentItem?.asset else { return }
            let length = (try? await asset.load(.duration))?.seconds ?? 0
            let group = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard player === new else { return }
            duration = length.isFinite ? length : 0
            self.group = group
            subtitles = group?.options.filter { $0.mediaType != .metadata } ?? []
        }
    }

    /// Lets go of a video, or of whichever is playing.
    func detach(_ old: AVPlayer? = nil) {
        guard let player, old == nil || old === player else { return }
        player.pause()
        player.seek(to: .zero)
        if let observer { player.removeTimeObserver(observer) }
        if let ending { NotificationCenter.default.removeObserver(ending) }
        self.player = nil
        (observer, ending, group, subtitle, range, wanted) = (nil, nil, nil, nil, nil, nil)
        (time, duration, playing, scrubbing, seeking, subtitles) = (0, 0, false, false, false, [])
    }

    func play() {
        guard let player else { return }
        session()
        if end > 0 && time >= end - 0.05 { seek(to: start) }
        playing = true
        player.play()
    }

    func pause() {
        playing = false
        player?.pause()
    }

    func toggle() { playing ? pause() : play() }

    func setMuted(_ silent: Bool) {
        muted = silent
        player?.isMuted = silent
        session()
    }

    /// Silent video leaves other apps' music alone; with sound it plays despite the silent switch.
    private func session() {
        try? AVAudioSession.sharedInstance().setCategory(muted ? .ambient : .playback)
    }

    /// Jumps there, skipping positions a moving finger has already left.
    func seek(to seconds: Double) {
        time = seconds
        guard !seeking else { wanted = seconds; return }
        guard let player else { return }
        seeking = true
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player === player else { return }
                self.seeking = false
                if let next = self.wanted {
                    self.wanted = nil
                    self.seek(to: next)
                }
            }
        }
    }

    func choose(_ option: AVMediaSelectionOption?) {
        guard let group else { return }
        player?.currentItem?.select(option, in: group)
        subtitle = option
    }

    private func tick(_ now: Double) {
        guard !scrubbing, !seeking else { return }
        time = now
        if playing, range != nil, now >= end { loop() }
    }

    private func loop() {
        seek(to: start)
        if playing && !scrubbing { player?.play() }
    }
}

/// The video itself, without the system's controls.
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    static func surface(for player: AVPlayer) -> Surface {
        let view = Surface()
        view.video.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        view.video.player = player
        return view
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.video.player !== player { view.video.player = player }
    }
}

/// The viewer's one view of a video, which the page and the info panel hand to each other.
/// A second view of the same player would start out empty and flash the still picture.
struct MovableSurface: UIViewRepresentable {
    let surface: PlayerSurface.Surface
    /// Whether the video belongs here at the moment.
    let holds: Bool

    final class Host: UIView {
        // Takes the video only when it is newly this view's turn. The info panel is drawn again
        // while it goes away, and would otherwise take the video with it.
        var surface: PlayerSurface.Surface? { didSet { if surface !== oldValue { adopt() } } }

        private func adopt() {
            guard let surface else { return }
            if surface.superview !== self { addSubview(surface) }
            surface.frame = bounds
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if surface?.superview === self { surface?.frame = bounds }
        }
    }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.isUserInteractionEnabled = false
        return host
    }

    func updateUIView(_ host: Host, context: Context) {
        host.surface = holds ? surface : nil
    }
}

/// Play, position, subtitles and sound, above the thumbnail strip.
struct VideoBar: View {
    let playback: Playback
    /// Out of sight, so there is no need to follow the video.
    var idle = false
    /// Where the drag began.
    @State private var from: Double?

    var body: some View {
        VStack(spacing: 10) {
            if playback.scrubbing {
                HStack {
                    Text(clock(playback.time, hundredths: true))
                    Spacer()
                    Text(clock(playback.duration - playback.time, hundredths: false))
                }
                .font(.footnote.weight(.semibold).monospacedDigit())
                .transition(.opacity)
            }
            HStack(spacing: 14) {
                if !playback.scrubbing {
                    button(playback.playing ? "pause.fill" : "play.fill", playback.playing ? "Pause" : "Play") {
                        playback.toggle()
                    }
                }
                track
                if !playback.scrubbing {
                    if !playback.subtitles.isEmpty { captions }
                    button(playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           playback.muted ? "Unmute" : "Mute") {
                        playback.setMuted(!playback.muted)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, playback.scrubbing ? 14 : 2)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .rect(cornerRadius: playback.scrubbing ? 30 : 24))
        .padding(.horizontal, 16)
        .animation(.spring(duration: 0.3), value: playback.scrubbing)
    }

    private var track: some View {
        GeometryReader { proxy in
            let part = !idle && playback.duration > 0 ? min(max(playback.time / playback.duration, 0), 1) : 0
            let height: CGFloat = playback.scrubbing ? 14 : 7
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.25))
                Rectangle().fill(.primary).frame(width: max(proxy.size.width * part, height / 2))
            }
            .frame(height: height)
            .clipShape(.capsule)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            // Dragging moves from where the video is, wherever on the bar the finger lands.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard playback.duration > 0 else { return }
                        let start = from ?? playback.time
                        from = start
                        playback.scrubbing = true
                        let moved = value.translation.width / proxy.size.width * playback.duration
                        playback.seek(to: min(max(start + moved, 0), playback.duration))
                    }
                    .onEnded { _ in
                        from = nil
                        playback.scrubbing = false
                    }
            )
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(idle ? "" : clock(playback.time, hundredths: false))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 5.0 : -5.0
            playback.seek(to: min(max(playback.time + step, 0), playback.duration))
        }
    }

    private var captions: some View {
        Menu {
            Button { playback.choose(nil) } label: {
                if playback.subtitle == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            ForEach(playback.subtitles, id: \.self) { option in
                Button { playback.choose(option) } label: {
                    if playback.subtitle == option {
                        Label(option.displayName, systemImage: "checkmark")
                    } else {
                        Text(option.displayName)
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble").font(.title3).frame(width: 30, height: 44)
        }
        .tint(.primary)
        .accessibilityLabel("Subtitles")
    }

    private func button(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// 01:09, or 00:25.53 while scrubbing.
func clock(_ seconds: Double, hundredths: Bool) -> String {
    let all = max(Int((seconds * 100).rounded()), 0)
    let text = String(format: "%02d:%02d", all / 6000, all / 100 % 60)
    return hundredths ? text + String(format: ".%02d", all % 100) : text
}
