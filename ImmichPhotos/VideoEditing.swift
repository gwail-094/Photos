import AVFoundation
import CoreImage
import SwiftUI

/// Turning an edit recipe into a video.
enum VideoEdit {
    /// What changes the pictures, leaving trim and sound aside.
    static func look(of recipe: EditRecipe) -> EditRecipe {
        var look = recipe
        (look.trimStart, look.trimEnd, look.silent, look.caption) = (nil, nil, nil, nil)
        return look
    }

    static func frame(of asset: AVAsset, at seconds: Double) async throws -> CIImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        return CIImage(cgImage: image)
    }

    /// Small pictures spread along the video, for the trim strip.
    static func strip(of asset: AVAsset, length: Double, count: Int) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        var pictures: [UIImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: length * (Double(index) + 0.5) / Double(count), preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { pictures.append(UIImage(cgImage: image)) }
        }
        return pictures
    }

    /// Applies adjustments, filter and crop to every frame. Nil when the pictures are untouched.
    static func composition(for asset: AVAsset, recipe: EditRecipe) async throws -> AVVideoComposition? {
        let look = look(of: recipe)
        guard look != EditRecipe(), let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (size, turn) = try await track.load(.naturalSize, .preferredTransform)
        let upright = CGRect(origin: .zero, size: size).applying(turn).size
        let blank = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: upright))
        let cut = look.apply(to: blank).extent.size
        let made = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            request.finish(with: look.apply(to: request.sourceImage), context: nil)
        }
        // Video encoders want even sizes.
        made.renderSize = CGSize(width: (cut.width / 2).rounded(.down) * 2, height: (cut.height / 2).rounded(.down) * 2)
        return made
    }

    /// Writes the edited video to a new file.
    static func export(_ asset: AVAsset, recipe: EditRecipe, to url: URL) async throws {
        let failed = ImmichError(errorDescription: "The edited video couldn't be made.")
        var source = asset
        if recipe.silent == true {
            let silent = AVMutableComposition()
            guard let track = try await asset.loadTracks(withMediaType: .video).first,
                  let copy = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw failed }
            let (range, turn) = try await track.load(.timeRange, .preferredTransform)
            try copy.insertTimeRange(range, of: track, at: .zero)
            copy.preferredTransform = turn
            source = silent
        }
        let composition = try await composition(for: source, recipe: recipe)
        // Only cutting or muting can copy the video as it is, without losing quality.
        let preset = composition == nil ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: source, presetName: preset) else { throw failed }
        session.videoComposition = composition
        let length = try await asset.load(.duration).seconds
        let start = recipe.trimStart ?? 0, end = recipe.trimEnd ?? length
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                        end: CMTime(seconds: end, preferredTimescale: 600))
        try await session.export(to: url, as: .mov)
    }

    static func temporary() -> URL {
        URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
    }
}

/// The filmstrip with its two handles.
struct TrimStrip: View {
    let playback: Playback
    let frames: [UIImage]
    @Binding var start: Double?
    @Binding var end: Double?
    /// A finger is on a handle or the position.
    @Binding var active: Bool

    private enum Grip { case start, end, position }
    @State private var grip: Grip?
    private let handle: CGFloat = 18

    private var length: Double { playback.duration }
    private var lower: Double { start ?? 0 }
    private var upper: Double { end ?? length }
    private var trimmed: Bool { start != nil || end != nil || grip == .start || grip == .end }

    var body: some View {
        HStack(spacing: 2) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 44, height: 48)
                    .background(Color(.systemGray2))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.playing ? "Pause" : "Play")
            strip
        }
        .clipShape(.rect(cornerRadius: 8))
        .padding(.horizontal, 16)
    }

    private var strip: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width - handle * 2, 1)
            let x = { (seconds: Double) in handle + width * (length > 0 ? seconds / length : 0) }
            let left = x(lower) - handle, right = x(upper) + handle
            ZStack(alignment: .topLeading) {
                Color(.systemGray4)
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { index in
                        Image(uiImage: frames[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: width / CGFloat(max(frames.count, 1)), height: 40)
                            .clipped()
                    }
                }
                .padding(.leading, handle)
                .padding(.top, 4)
                // What gets cut away is dimmed.
                Color.black.opacity(0.65).frame(width: max(left, 0))
                Color.black.opacity(0.65).frame(width: max(proxy.size.width - right, 0)).offset(x: right)
                frame(width: right - left).offset(x: left)
                if grip != .start && grip != .end {
                    Capsule()
                        .fill(.white)
                        .frame(width: 4, height: 44)
                        .shadow(radius: 2)
                        .offset(x: x(min(max(playback.time, lower), upper)) - 2, y: 2)
                }
            }
            .contentShape(.rect)
            .gesture(drag(width: width, x: x))
            .overlay(alignment: .topLeading) {
                if let grip {
                    let at = grip == .start ? lower : grip == .end ? upper : playback.time
                    Text(clock(at, hundredths: true))
                        .font(.footnote.monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.systemGray3), in: .rect(cornerRadius: 6))
                        .fixedSize()
                        .position(x: min(max(x(at), 36), proxy.size.width - 36), y: -20)
                }
            }
        }
        .frame(height: 48)
        .accessibilityElement()
        .accessibilityLabel("Trim")
        .accessibilityValue("\(clock(lower, hundredths: false)) to \(clock(upper, hundredths: false))")
    }

    private func frame(width: CGFloat) -> some View {
        let colour = trimmed ? Color.yellow : Color(.systemGray2)
        return HStack(spacing: 0) {
            ForEach(["chevron.compact.left", "chevron.compact.right"], id: \.self) { arrow in
                Image(systemName: arrow)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(trimmed ? .black : .white)
                    .frame(width: handle, height: 48)
                    .background(colour)
                if arrow.hasSuffix("left") { Spacer(minLength: 0) }
            }
        }
        .frame(width: max(width, handle * 2), height: 48)
        .overlay(alignment: .top) { colour.frame(height: 4) }
        .overlay(alignment: .bottom) { colour.frame(height: 4) }
        .clipShape(.rect(cornerRadius: 8))
    }

    private func drag(width: CGFloat, x: @escaping (Double) -> CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard length > 0 else { return }
                if grip == nil {
                    let touch = value.startLocation.x
                    let toStart = abs(touch - (x(lower) - handle / 2)), toEnd = abs(touch - (x(upper) + handle / 2))
                    grip = min(toStart, toEnd) < 24 ? (toStart < toEnd ? .start : .end) : .position
                    active = true
                    playback.pause()
                    playback.scrubbing = true
                }
                let at = min(max((value.location.x - handle) / width * length, 0), length)
                // Keep at least a second.
                let room = min(1, length)
                switch grip {
                case .start:
                    let next = min(at, upper - room)
                    start = next > 0.05 ? next : nil
                    playback.seek(to: max(next, 0))
                case .end:
                    let next = max(at, lower + room)
                    end = next < length - 0.05 ? next : nil
                    playback.seek(to: min(next, length))
                default:
                    playback.seek(to: min(max(at, lower), upper))
                }
            }
            .onEnded { _ in
                grip = nil
                active = false
                playback.scrubbing = false
                playback.range = lower...upper
            }
    }
}
