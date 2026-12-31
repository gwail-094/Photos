import SwiftUI

/// The photo to clean up: one finger draws, two fingers zoom and move it.
struct CleanCanvas: UIViewRepresentable {
    let image: UIImage?
    /// How wide the brush looks on screen, whatever the zoom.
    let brush: CGFloat
    let working: Bool
    let enabled: Bool
    /// Points as fractions of the picture, whether it was only a tap, and the brush's width
    /// as a fraction of the picture's long side.
    let onStroke: ([CGPoint], Bool, Double) -> Void

    func makeUIView(context: Context) -> Canvas { Canvas() }

    func updateUIView(_ view: Canvas, context: Context) {
        view.brush = brush
        view.enabled = enabled && !working
        view.onStroke = onStroke
        // The drawn line stays until the removal is finished.
        if view.working && !working { view.clear() }
        view.working = working
        view.show(image)
    }

    final class Canvas: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var brush: CGFloat = 30
        var enabled = false
        var working = false
        var onStroke: ([CGPoint], Bool, Double) -> Void = { _, _, _ in }

        private let photo = UIImageView()
        private let line = CAShapeLayer()
        private var points: [CGPoint] = []
        /// How far the finger has strayed, in screen points.
        private var strayed: CGFloat = 0
        private var began = CGPoint.zero
        private var laidOut = CGSize.zero
        private let draw = UILongPressGestureRecognizer()

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 8
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            panGestureRecognizer.minimumNumberOfTouches = 2

            line.fillColor = nil
            line.strokeColor = UIColor.white.withAlphaComponent(0.55).cgColor
            line.lineCap = .round
            line.lineJoin = .round
            photo.layer.addSublayer(line)
            photo.clipsToBounds = true
            photo.isAccessibilityElement = true
            photo.accessibilityLabel = "Photo to clean up"
            addSubview(photo)

            // Starts at once, so the line begins exactly where the finger does.
            draw.minimumPressDuration = 0
            draw.allowableMovement = .greatestFiniteMagnitude
            draw.delegate = self
            draw.addTarget(self, action: #selector(drawn))
            addGestureRecognizer(draw)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ image: UIImage?) {
            guard image !== photo.image else { return }
            let refit = photo.image?.size != image?.size
            photo.image = image
            if refit {
                laidOut = .zero
                setNeedsLayout()
            }
        }

        func clear() {
            points = []
            line.path = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != laidOut, let size = photo.image?.size, size.width > 0 else { return }
            laidOut = bounds.size
            zoomScale = 1
            let fit = min(bounds.width / size.width, bounds.height / size.height)
            photo.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            contentSize = photo.frame.size
            center()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        /// Keeps a picture smaller than the view in its middle.
        private func center() {
            let across = max((bounds.width - contentSize.width) / 2, 0)
            let down = max((bounds.height - contentSize.height) / 2, 0)
            contentInset = UIEdgeInsets(top: down, left: across, bottom: down, right: across)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        // A second finger means zooming or moving, not drawing.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { abandon() }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { abandon() }

        private func abandon() {
            guard draw.state == .began || draw.state == .changed else { return }
            draw.isEnabled = false
            draw.isEnabled = true
            if !working { clear() }
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === pinchGestureRecognizer || other === panGestureRecognizer
        }

        @objc private func drawn(_ gesture: UILongPressGestureRecognizer) {
            guard enabled, photo.bounds.width > 0 else { return }
            if gesture.numberOfTouches > 1 {
                abandon()
                return
            }
            switch gesture.state {
            case .began:
                clear()
                strayed = 0
                began = gesture.location(in: self)
                add(gesture.location(in: photo))
            case .changed:
                let now = gesture.location(in: self)
                strayed = max(strayed, hypot(now.x - began.x, now.y - began.y))
                add(gesture.location(in: photo))
            case .ended:
                guard !points.isEmpty else { return }
                let size = photo.bounds.size
                onStroke(points.map { CGPoint(x: $0.x / size.width, y: $0.y / size.height) },
                         strayed < 8, brush / zoomScale / max(size.width, size.height))
            default:
                if !working { clear() }
            }
        }

        private func add(_ point: CGPoint) {
            let size = photo.bounds.size
            points.append(CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height)))
            let path = CGMutablePath()
            path.addLines(between: points.count > 1 ? points : [points[0], points[0]])
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            line.lineWidth = brush / zoomScale
            line.path = path
            CATransaction.commit()
        }
    }
}
