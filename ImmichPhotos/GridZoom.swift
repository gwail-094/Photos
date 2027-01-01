import SwiftUI

/// A pinch on the grid that is under way.
struct GridZoom {
    /// Columns across right now, anywhere between the real levels.
    var columns: CGFloat
    /// How far down the screen the anchor point of the anchor photo is.
    var finger: CGFloat
    /// The line the grid grows from, from its left edge. It stays where the pinch started,
    /// so that fingers drifting sideways don't drag the grid with them.
    let pivot: CGFloat
    let from: Int
    let anchor: Int
    /// The anchor point within that photo, from 0 to 1.
    let unit: CGPoint
    var settling = false
}

/// Where the photos of one column count sit, in the grid's own coordinates.
struct GridLevel {
    let columns: Int
    let count: Int
    let width: CGFloat
    let blanks: Int

    var side: CGFloat { (width - 2 * CGFloat(columns - 1)) / CGFloat(columns) }
    var pitch: CGFloat { side + 2 }
    var rows: Int { (count + blanks + columns - 1) / columns }
    var height: CGFloat { CGFloat(rows) * pitch - 2 }

    func point(of index: Int, unit: CGPoint) -> CGPoint {
        let slot = index + blanks
        return CGPoint(x: CGFloat(slot % columns) * pitch + unit.x * side,
                       y: CGFloat(slot / columns) * pitch + unit.y * side)
    }
}

/// The grid while it is being pinched: the two nearest layouts, scaled about the fingers and
/// faded into one another.
struct ZoomStage: View, Animatable {
    var columns: CGFloat
    var finger: CGFloat
    let pivot: CGFloat
    let anchor: Int
    let unit: CGPoint
    let items: [LibraryItem]
    let levels: [GridLevel]
    /// The grid's left edge on screen.
    let left: CGFloat
    let fit: Bool
    let symbol: (LibraryItem) -> String?
    /// Changes when more pictures have arrived.
    let loaded: Int

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(columns, finger) }
        set { (columns, finger) = (newValue.first, newValue.second) }
    }

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            Canvas { context, size in
                let lower = levels.last { CGFloat($0.columns) <= columns } ?? levels[0]
                let upper = levels.first { CGFloat($0.columns) >= columns } ?? levels[levels.count - 1]
                var mix = 0.0
                if upper.columns != lower.columns {
                    let t = (log(columns) - log(CGFloat(lower.columns)))
                        / (log(CGFloat(upper.columns)) - log(CGFloat(lower.columns)))
                    let eased = min(max((t - 0.15) / 0.7, 0), 1)
                    mix = eased * eased * (3 - 2 * eased)
                }
                if mix > 0 { draw(upper, opacity: mix, in: context, size: size, origin: origin) }
                if mix < 1 { draw(lower, opacity: 1 - mix, in: context, size: size, origin: origin) }
            }
        }
        .background(Color(.systemBackground))
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func draw(_ level: GridLevel, opacity: Double, in context: GraphicsContext,
                      size: CGSize, origin: CGPoint) {
        var context = context
        context.opacity = opacity
        let scale = CGFloat(level.columns) / columns
        let point = level.point(of: anchor, unit: unit)
        // At a settled level the scale is 1, which puts the sides back on the screen's.
        let x = pivot * (1 - scale) + left - origin.x
        let y = finger - point.y * scale - origin.y
        let pitch = level.pitch * scale
        guard pitch > 0, level.count > 0 else { return }
        let first = max(Int((-y / pitch).rounded(.down)), 0)
        let last = min(Int(((size.height - y) / pitch).rounded(.down)), level.rows - 1)
        guard first <= last else { return }

        for row in first...last {
            for column in 0..<level.columns {
                let index = row * level.columns + column - level.blanks
                guard index >= 0, index < level.count else { continue }
                let cell = CGRect(x: x + CGFloat(column) * pitch, y: y + CGFloat(row) * pitch,
                                  width: level.side * scale, height: level.side * scale)
                draw(items[index], in: cell, level: level, context: context)
            }
        }
    }

    private func draw(_ item: LibraryItem, in cell: CGRect, level: GridLevel, context: GraphicsContext) {
        var tile = context
        tile.clip(to: Path(cell))
        if let image = Thumbnail.cached(item.id), image.size.width > 0, image.size.height > 0 {
            let ratios = (cell.width / image.size.width, cell.height / image.size.height)
            let ratio = fit ? min(ratios.0, ratios.1) : max(ratios.0, ratios.1)
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            tile.draw(Image(uiImage: image), in: CGRect(
                x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height))
        } else {
            tile.fill(Path(cell), with: .color(Color(.secondarySystemBackground)))
        }

        let mark = symbol(item)
        guard item.isVideo || mark != nil else { return }
        let small = level.columns > 3
        let shade = CGRect(x: cell.minX, y: cell.maxY - (small ? 28 : 48), width: cell.width, height: small ? 28 : 48)
        tile.fill(Path(shade), with: .linearGradient(
            Gradient(colors: [.clear, .black.opacity(0.5)]),
            startPoint: CGPoint(x: shade.midX, y: shade.minY), endPoint: CGPoint(x: shade.midX, y: shade.maxY)))
        let inset: CGFloat = small ? 3 : 6
        if let mark {
            let text = Text(Image(systemName: mark)).font(.system(size: small ? 9 : 13, weight: .semibold))
                .foregroundStyle(.white)
            tile.draw(text, at: CGPoint(x: cell.maxX - inset, y: cell.maxY - inset), anchor: .bottomTrailing)
        }
        if item.isVideo {
            let length = Duration.seconds(item.seconds).formatted(.time(pattern: .minuteSecond))
            tile.draw(Text(length).font(.caption.weight(.semibold)).foregroundStyle(.white),
                      at: CGPoint(x: cell.minX + 6, y: cell.maxY - 6), anchor: .bottomLeading)
        }
    }
}

/// A pinch, with where it is on screen.
struct Pinch: UIGestureRecognizerRepresentable {
    let began: (CGPoint) -> Void
    let changed: (_ scale: CGFloat, _ location: CGPoint) -> Void
    /// The speed of the scale at the end.
    let ended: (_ scale: CGFloat, _ speed: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        return pinch
    }

    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        switch pinch.state {
        case .began:
            began(pinch.location(in: nil))
        case .changed:
            // With one finger lifted the middle jumps to the other one.
            if pinch.numberOfTouches >= 2 { changed(pinch.scale, pinch.location(in: nil)) }
        case .ended: ended(pinch.scale, pinch.velocity)
        case .cancelled, .failed: ended(pinch.scale, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
