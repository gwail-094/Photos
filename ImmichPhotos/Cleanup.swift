import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import CoreVideo
import Vision

/// Something removed from a photo: what the model painted there, as a see-through patch.
struct Cleanup: Codable, Equatable {
    /// Where it goes, as fractions of the uploaded picture, from the top left.
    var rect: CGRect
    var patch: Data

    static func apply(_ cleanups: [Cleanup]?, to source: CIImage) -> CIImage {
        (cleanups ?? []).reduce(source) { image, cleanup in
            guard let patch = CIImage(data: cleanup.patch), patch.extent.width > 0 else { return image }
            let frame = image.extent
            let part = cleanup.rect
            let place = CGAffineTransform(scaleX: part.width * frame.width / patch.extent.width,
                                          y: part.height * frame.height / patch.extent.height)
                .concatenating(.init(translationX: frame.minX + part.minX * frame.width,
                                     y: frame.minY + (1 - part.maxY) * frame.height))
            return patch.transformed(by: place).composited(over: image).cropped(to: frame)
        }
    }
}

/// Room added around a photo, painted by the model.
struct Extension: Codable, Equatable {
    /// How much was added on each side, as a fraction of the picture's width and height.
    /// The same all round, so turning and flipping don't move it.
    var amount: Double
    /// The new border, see-through where the photo is, over the whole enlarged picture.
    var patch: Data

    static func apply(_ added: Extension?, to source: CIImage) -> CIImage {
        guard let added, let patch = CIImage(data: added.patch), patch.extent.width > 0 else { return source }
        let frame = source.extent
        let size = Self.size(of: frame.size, amount: added.amount)
        let whole = CGRect(origin: .zero, size: size)
        let photo = source.transformed(by: .init(translationX: (size.width - frame.width) / 2 - frame.minX,
                                                 y: (size.height - frame.height) / 2 - frame.minY))
        let ring = patch.transformed(by: .init(scaleX: size.width / patch.extent.width,
                                               y: size.height / patch.extent.height))
        return ring.composited(over: photo).cropped(to: whole)
    }

    static func size(of photo: CGSize, amount: Double) -> CGSize {
        CGSize(width: (photo.width * (1 + 2 * amount)).rounded(), height: (photo.height * (1 + 2 * amount)).rounded())
    }
}

/// Finds what to remove and has the model fill the hole.
enum Remover {
    /// Points are fractions of the picture, from the top left; the width is a fraction of its long side.
    struct Stroke: Sendable {
        var points: [CGPoint]
        var width: Double
    }

    private static let context = CIContext()
    private static let side = 800

    /// White where the finger went, at a working size.
    static func mask(of stroke: Stroke, size: CGSize) -> CIImage? {
        let shrink = min(1, 2048 / max(size.width, size.height))
        let width = Int(size.width * shrink), height = Int(size.height * shrink)
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        canvas.setStrokeColor(gray: 1, alpha: 1)
        canvas.setLineCap(.round)
        canvas.setLineJoin(.round)
        canvas.setLineWidth(stroke.width * Double(max(width, height)))
        let points = stroke.points.map { CGPoint(x: $0.x * Double(width), y: (1 - $0.y) * Double(height)) }
        guard let first = points.first else { return nil }
        canvas.move(to: first)
        for point in points.count > 1 ? Array(points.dropFirst()) : [first] { canvas.addLine(to: point) }
        canvas.strokePath()
        return canvas.makeImage().map {
            CIImage(cgImage: $0).transformed(by: .init(scaleX: size.width / Double(width),
                                                       y: size.height / Double(height)))
        }
    }

    /// The whole subject under a tap, if Vision sees one there.
    static func subject(at point: CGPoint, in image: CIImage) -> CIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: image)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first else { return nil }
        let labels = found.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labels) else { return nil }
        let x = min(Int(point.x * Double(CVPixelBufferGetWidth(labels))), CVPixelBufferGetWidth(labels) - 1)
        let y = min(Int(point.y * Double(CVPixelBufferGetHeight(labels))), CVPixelBufferGetHeight(labels) - 1)
        let label = base.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(labels) + x, as: UInt8.self)
        guard label > 0, let mask = try? found.generateScaledMaskForImage(forInstances: [Int(label)], from: handler)
        else { return nil }
        return CIImage(cvPixelBuffer: mask)
    }

    /// The part of the picture a mask covers, in Core Image's coordinates.
    private static func bounds(of mask: CIImage) -> CGRect? {
        let width = 256, height = 256
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let small = mask.transformed(by: .init(scaleX: Double(width) / mask.extent.width,
                                               y: Double(height) / mask.extent.height))
        context.render(small, toBitmap: &pixels, rowBytes: width * 4,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: nil)
        var left = width, right = -1, top = height, bottom = -1
        for row in 0..<height {
            for column in 0..<width where pixels[(row * width + column) * 4] > 100 {
                left = min(left, column); right = max(right, column)
                top = min(top, row); bottom = max(bottom, row)
            }
        }
        guard right >= 0 else { return nil }
        // Rows come from the top; Core Image counts from the bottom.
        let across = mask.extent.width / Double(width), down = mask.extent.height / Double(height)
        return CGRect(x: Double(left) * across, y: Double(height - 1 - bottom) * down,
                      width: Double(right - left + 1) * across, height: Double(bottom - top + 1) * down)
    }

    /// Adds a border and has the model fill it. It grows a little at a time, which keeps the
    /// new parts closer to what is really there.
    static func extend(_ image: CIImage, by amount: Double, with model: MLModel) throws -> Extension? {
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let gray = CGColorSpaceCreateDeviceGray()
        let total = 1 + 2 * amount
        /// A centered square holding this fraction of the whole.
        func inner(_ fraction: Double) -> CGRect {
            square.insetBy(dx: Double(side) * (1 - fraction) / 2, dy: Double(side) * (1 - fraction) / 2)
        }
        /// White outside the rectangle.
        func outside(_ hole: CGRect) -> CIImage {
            CIImage(color: .black).cropped(to: hole).composited(over: CIImage(color: .white).cropped(to: square))
        }

        let start = inner(1 / total)
        let photo = image
            .transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: .init(scaleX: start.width / image.extent.width, y: start.height / image.extent.height))
            .transformed(by: .init(translationX: start.minX, y: start.minY))
        var canvas = photo.clampedToExtent().cropped(to: square)

        let passes = max(Int((amount / 0.08).rounded(.up)), 1)
        for pass in 1...passes {
            let before = inner((1 + 2 * amount * Double(pass - 1) / Double(passes)) / total)
            let after = inner((1 + 2 * amount * Double(pass) / Double(passes)) / total)
            // Reach a little into what is already there, so no seam shows.
            let mask = outside(before.insetBy(dx: 4, dy: 4))
            // The model sees only what has been filled so far, scaled up to use its whole size.
            let zoom = Double(side) / after.width
            let onto = CGAffineTransform(translationX: -after.minX, y: -after.minY)
                .concatenating(.init(scaleX: zoom, y: zoom))
            guard let picture = context.createCGImage(canvas.transformed(by: onto), from: square,
                                                      format: .RGBA8, colorSpace: srgb),
                  let cover = context.createCGImage(mask.transformed(by: onto), from: square, format: .L8, colorSpace: gray),
                  let pictureSlot = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
                  let maskSlot = model.modelDescription.inputDescriptionsByName["mask"]?.imageConstraint
            else { return nil }
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(cgImage: picture, constraint: pictureSlot),
                "mask": MLFeatureValue(cgImage: cover, constraint: maskSlot),
            ])
            guard let output = try model.prediction(from: input).featureValue(for: "output")?.imageBufferValue
            else { return nil }
            let filled = CIImage(cvPixelBuffer: output).transformed(by: onto.inverted())
            let blend = CIFilter.blendWithMask()
            blend.inputImage = filled.clampedToExtent()
            blend.backgroundImage = canvas
            blend.maskImage = mask
            guard let next = blend.outputImage?.cropped(to: square),
                  // Rendered now, or every pass would be worked out again in the next.
                  let flat = context.createCGImage(next, from: square, format: .RGBA8, colorSpace: srgb)
            else { return nil }
            canvas = CIImage(cgImage: flat)
        }

        let ring = CIFilter.blendWithMask()
        ring.inputImage = canvas
        ring.backgroundImage = CIImage.empty()
        ring.maskImage = outside(start.insetBy(dx: 4, dy: 4)).clampedToExtent()
            .applyingGaussianBlur(sigma: 2).cropped(to: square)
        guard let result = ring.outputImage?.cropped(to: square),
              let data = context.pngRepresentation(of: result, format: .RGBA8, colorSpace: srgb) else { return nil }
        return Extension(amount: amount, patch: data)
    }

    /// Paints over the masked part, looking at its surroundings.
    static func remove(_ mask: CIImage, from image: CIImage, with model: MLModel) throws -> Cleanup? {
        let frame = image.extent
        guard let hole = bounds(of: mask) else { return nil }
        // Give it plenty of surroundings to copy from.
        let wanted = max(max(hole.width, hole.height) * 2.2, 400)
        let size = CGSize(width: min(wanted, frame.width), height: min(wanted, frame.height))
        let part = CGRect(x: min(max(hole.midX - size.width / 2, 0), frame.width - size.width),
                          y: min(max(hole.midY - size.height / 2, 0), frame.height - size.height),
                          width: size.width, height: size.height).integral.intersection(frame)

        func fitted(_ source: CIImage) -> CIImage {
            source.cropped(to: part)
                .transformed(by: .init(translationX: -part.minX, y: -part.minY))
                .transformed(by: .init(scaleX: Double(side) / part.width, y: Double(side) / part.height))
        }
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        // A little wider than drawn, so no outline is left behind.
        let grown = fitted(mask).clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": 8])
            .cropped(to: square)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let picture = context.createCGImage(fitted(image), from: square, format: .RGBA8, colorSpace: srgb),
              let cover = context.createCGImage(grown, from: square, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()),
              let pictureSlot = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let maskSlot = model.modelDescription.inputDescriptionsByName["mask"]?.imageConstraint
        else { return nil }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(cgImage: picture, constraint: pictureSlot),
            "mask": MLFeatureValue(cgImage: cover, constraint: maskSlot),
        ])
        guard let output = try model.prediction(from: input).featureValue(for: "output")?.imageBufferValue
        else { return nil }

        // Keep only the filled spot, with a soft edge.
        let blend = CIFilter.blendWithMask()
        blend.inputImage = CIImage(cvPixelBuffer: output)
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = grown.clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: square)
        guard let result = blend.outputImage?.cropped(to: square),
              let data = context.pngRepresentation(of: result, format: .RGBA8, colorSpace: srgb) else { return nil }
        return Cleanup(rect: CGRect(x: part.minX / frame.width, y: 1 - part.maxY / frame.height,
                                    width: part.width / frame.width, height: part.height / frame.height),
                       patch: data)
    }
}
