import CoreImage
import CoreImage.CIFilterBuiltins

/// Everything the crop tool changes. Applied in this order: flip, quarter turns, perspective,
/// straighten, then crop.
struct EditRecipe: Codable, Equatable {
    var mirrored = false
    /// Quarter turns to the left.
    var turns = 0
    /// Degrees, -45 to 45.
    var straighten = 0.0
    /// Perspective, -30 to 30.
    var vertical = 0.0
    var horizontal = 0.0
    /// The part kept, as fractions of the turned picture, from the top left.
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Immich can crop, turn and flip, but not straighten or change perspective.
    var fitsImmich: Bool { straighten == 0 && vertical == 0 && horizontal == 0 }

    mutating func rotateLeft() {
        turns = (turns + 1) % 4
        crop = CGRect(x: crop.minY, y: 1 - crop.maxX, width: crop.height, height: crop.width)
        (vertical, horizontal) = (horizontal, -vertical)
    }

    mutating func flip() {
        mirrored.toggle()
        turns = (4 - turns) % 4
        crop.origin.x = 1 - crop.maxX
        straighten = -straighten
        horizontal = -horizontal
    }

    // MARK: Drawing

    /// The picture with everything but the crop applied, at the origin.
    func straightened(_ source: CIImage) -> CIImage {
        var image = source
        if mirrored { image = image.oriented(.upMirrored) }
        switch turns {
        case 1: image = image.oriented(.left)
        case 2: image = image.oriented(.down)
        case 3: image = image.oriented(.right)
        default: break
        }
        image = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
        let frame = image.extent
        let width = frame.width, height = frame.height

        if vertical != 0 || horizontal != 0 {
            // Tip the picture away in 3D and look at it through a 28 mm lens.
            let pitch = vertical * 2 / 3 * .pi / 180, yaw = horizontal * 2 / 3 * .pi / 180
            let focal = max(width, height) * 28 / 36
            let corners = [(-0.5, 0.5), (0.5, 0.5), (0.5, -0.5), (-0.5, -0.5)].map { side -> CGPoint in
                let x = side.0 * width, y = side.1 * height
                let across = x * cos(yaw), up = y * cos(pitch)
                let depth = x * sin(yaw) + y * sin(pitch) * cos(yaw)
                return CGPoint(x: across * focal / (focal + depth), y: up * focal / (focal + depth))
            }
            let zoom = Self.cover(corners, width: width, height: height)
            let placed = corners.map { CGPoint(x: frame.midX + $0.x * zoom, y: frame.midY + $0.y * zoom) }
            let filter = CIFilter.perspectiveTransform()
            filter.inputImage = image
            filter.topLeft = placed[0]
            filter.topRight = placed[1]
            filter.bottomRight = placed[2]
            filter.bottomLeft = placed[3]
            image = filter.outputImage ?? image
        }
        if straighten != 0 {
            // Turning leaves empty corners, so zoom in just enough to hide them.
            let angle = straighten * .pi / 180
            let cover = cos(abs(angle)) + sin(abs(angle)) * max(width / height, height / width)
            image = image.transformed(by: Self.about(frame, scale: cover, angle: -angle))
        }
        return image.cropped(to: frame)
    }

    /// The finished picture.
    func apply(to source: CIImage) -> CIImage {
        let image = straightened(source)
        let width = image.extent.width, height = image.extent.height
        let part = CGRect(x: (crop.minX * width).rounded(), y: ((1 - crop.maxY) * height).rounded(),
                          width: (crop.width * width).rounded(), height: (crop.height * height).rounded())
        return image.cropped(to: part).transformed(by: .init(translationX: -part.minX, y: -part.minY))
    }

    /// How much to enlarge a four-cornered picture, centered on zero, so that it leaves no gap
    /// in a frame of this size.
    private static func cover(_ corners: [CGPoint], width: CGFloat, height: CGFloat) -> CGFloat {
        var zoom: CGFloat = 1
        for (i, a) in corners.enumerated() {
            let b = corners[(i + 1) % corners.count]
            // The edge's outward direction, and how far out the edge lies.
            let normal = CGPoint(x: a.y - b.y, y: b.x - a.x)
            let reach = normal.x * a.x + normal.y * a.y
            guard reach != 0 else { continue }
            let needed = abs(normal.x) * width / 2 + abs(normal.y) * height / 2
            zoom = max(zoom, needed / abs(reach))
        }
        return zoom
    }

    private static func about(_ frame: CGRect, scale: CGFloat, angle: CGFloat = 0) -> CGAffineTransform {
        CGAffineTransform(translationX: -frame.midX, y: -frame.midY)
            .concatenating(.init(scaleX: scale, y: scale))
            .concatenating(.init(rotationAngle: angle))
            .concatenating(.init(translationX: frame.midX, y: frame.midY))
    }

    // MARK: Immich

    /// Immich cuts first, from the picture as uploaded, then turns (clockwise) and flips.
    func immichEdits(width: Int, height: Int) -> [[String: Any]] {
        var edits: [[String: Any]] = []
        let a = unturned(CGPoint(x: crop.minX, y: crop.minY))
        let b = unturned(CGPoint(x: crop.maxX, y: crop.maxY))
        let x = max(Int((min(a.x, b.x) * Double(width)).rounded()), 0)
        let y = max(Int((min(a.y, b.y) * Double(height)).rounded()), 0)
        let w = min(Int((abs(a.x - b.x) * Double(width)).rounded()), width - x)
        let h = min(Int((abs(a.y - b.y) * Double(height)).rounded()), height - y)
        if w < width || h < height {
            edits.append(["action": "crop", "parameters": ["x": x, "y": y, "width": w, "height": h]])
        }
        let angle = (mirrored ? turns : 4 - turns) % 4 * 90
        if angle != 0 { edits.append(["action": "rotate", "parameters": ["angle": angle]]) }
        if mirrored { edits.append(["action": "mirror", "parameters": ["axis": "horizontal"]]) }
        return edits
    }

    /// Reads back what Immich has stored.
    init(immich edits: [ImmichEdit], width: Int, height: Int) {
        for edit in edits where edit.action != "crop" {
            if edit.action == "rotate" {
                turns = ((turns - (edit.parameters.angle ?? 0) / 90) % 4 + 4) % 4
            } else {
                mirrored.toggle()
                turns = (4 - turns) % 4
                if edit.parameters.axis == "vertical" { turns = (turns + 2) % 4 }
            }
        }
        if let cut = edits.first(where: { $0.action == "crop" })?.parameters,
           let x = cut.x, let y = cut.y, let w = cut.width, let h = cut.height {
            let a = turned(CGPoint(x: Double(x) / Double(width), y: Double(y) / Double(height)))
            let b = turned(CGPoint(x: Double(x + w) / Double(width), y: Double(y + h) / Double(height)))
            crop = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
    }

    init() {}

    /// Where a point of the uploaded picture ends up after flipping and turning.
    private func turned(_ point: CGPoint) -> CGPoint {
        let x = mirrored ? 1 - point.x : point.x, y = point.y
        return switch turns {
        case 1: CGPoint(x: y, y: 1 - x)
        case 2: CGPoint(x: 1 - x, y: 1 - y)
        case 3: CGPoint(x: 1 - y, y: x)
        default: CGPoint(x: x, y: y)
        }
    }

    private func unturned(_ point: CGPoint) -> CGPoint {
        let u = point.x, v = point.y
        let before = switch turns {
        case 1: CGPoint(x: 1 - v, y: u)
        case 2: CGPoint(x: 1 - u, y: 1 - v)
        case 3: CGPoint(x: v, y: 1 - u)
        default: point
        }
        return CGPoint(x: mirrored ? 1 - before.x : before.x, y: before.y)
    }
}
