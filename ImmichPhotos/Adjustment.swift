import CoreImage
import CoreImage.CIFilterBuiltins

/// The dials of the Adjust tab, in the order Photos lists them.
enum Adjustment: String, CaseIterable {
    case exposure, brilliance, highlights, shadows, contrast, brightness, blackPoint
    case saturation, vibrance, warmth, tint, sharpness, definition, noiseReduction, vignette

    var name: String {
        switch self {
        case .blackPoint: "BLACK POINT"
        case .noiseReduction: "NOISE REDUCTION"
        default: rawValue.uppercased()
        }
    }

    var symbol: String {
        switch self {
        case .exposure: "plusminus.circle"
        case .brilliance: "circle.and.line.horizontal"
        case .highlights: "circle.lefthalf.striped.horizontal.inverse"
        case .shadows: "circle.lefthalf.striped.horizontal"
        case .contrast: "circle.lefthalf.filled"
        case .brightness: "sun.max"
        case .blackPoint: "smallcircle.filled.circle"
        case .saturation: "circle.dotted.circle"
        case .vibrance: "camera.filters"
        case .warmth: "thermometer.medium"
        case .tint: "drop.halffull"
        case .sharpness: "righttriangle.fill"
        case .definition: "righttriangle"
        case .noiseReduction: "circle.bottomrighthalf.pattern.checkered"
        case .vignette: "circle.dashed.inset.filled"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .sharpness, .definition, .noiseReduction: 0...100
        default: -100...100
        }
    }
}

extension EditRecipe {
    /// The dials' effect on the picture. The vignette goes around the part that's kept.
    func adjusted(_ source: CIImage) -> CIImage {
        guard let adjustments, !adjustments.isEmpty else { return source }
        let extent = source.extent
        let size = max(extent.width, extent.height)
        func value(_ kind: Adjustment) -> Double? { adjustments[kind.rawValue].map { $0 / 100 } }
        var image = source

        if let v = value(.noiseReduction) {
            image = image.clampedToExtent()
                .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": v * 0.1, "inputSharpness": 0.4])
                .cropped(to: extent)
        }
        if let v = value(.exposure) {
            image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": v * 1.8])
        }

        // CIToneCurve already works on the screen's tone curve, where the middle is middle gray.
        /// Moves the points a quarter, half and three quarters of the way up.
        func curve(_ low: Double, _ mid: Double, _ high: Double) {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + low),
                "inputPoint2": CIVector(x: 0.5, y: 0.5 + mid),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + high),
                "inputPoint4": CIVector(x: 1, y: 1),
            ])
        }
        /// Scales and shifts each channel.
        func matrix(red: Double = 1, green: Double = 1, blue: Double = 1, shift: Double = 0) {
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0),
                "inputBiasVector": CIVector(x: shift, y: shift, z: shift, w: 0),
            ])
        }
        if let v = value(.brilliance) { curve(v * 0.13, v * 0.08, v * 0.01) }
        if let v = value(.highlights) { curve(0, v * 0.03, v * 0.15) }
        if let v = value(.shadows) { curve(v * 0.15, v * 0.03, 0) }
        if let v = value(.contrast) { curve(v * -0.12, 0, v * 0.12) }
        if let v = value(.brightness) { curve(v * 0.12, v * 0.17, v * 0.12) }
        // The colors are mixed on that tone curve too.
        image = image.applyingFilter("CILinearToSRGBToneCurve")
        if let v = value(.blackPoint) {
            let black = v * 0.15
            matrix(red: 1 / (1 - black), green: 1 / (1 - black), blue: 1 / (1 - black), shift: -black / (1 - black))
        }
        if let v = value(.saturation) {
            image = image.applyingFilter("CIColorControls", parameters: ["inputSaturation": 1 + v])
        }
        if let v = value(.vibrance) {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": v])
        }
        if let v = value(.warmth) { matrix(red: 1 + v * 0.16, blue: 1 - v * 0.16) }
        if let v = value(.tint) { matrix(red: 1 + v * 0.07, green: 1 - v * 0.13, blue: 1 + v * 0.07) }
        image = image.applyingFilter("CISRGBToneCurveToLinear")

        if let v = value(.definition) {
            image = image.clampedToExtent()
                .applyingFilter("CIUnsharpMask", parameters: ["inputRadius": size / 80, "inputIntensity": v * 0.9])
                .cropped(to: extent)
        }
        if let v = value(.sharpness) {
            image = image.clampedToExtent()
                .applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": v * 1.6,
                                                                  "inputRadius": max(1, size / 900)])
                .cropped(to: extent)
        }
        if let v = value(.vignette) {
            // Darkens the corners, or lightens them below zero.
            let shade = v > 0 ? 0.0 : 1.0
            let ring = CIFilter.radialGradient()
            ring.center = .zero
            ring.radius0 = 0.55
            ring.radius1 = 1.45
            ring.color0 = CIColor(red: shade, green: shade, blue: shade, alpha: 0)
            ring.color1 = CIColor(red: shade, green: shade, blue: shade, alpha: abs(v) * 0.85)
            let width = crop.width * extent.width, height = crop.height * extent.height
            let middle = CGPoint(x: extent.minX + crop.midX * extent.width, y: extent.minY + (1 - crop.midY) * extent.height)
            if let gradient = ring.outputImage?
                .transformed(by: CGAffineTransform(scaleX: width / 2, y: height / 2))
                .transformed(by: CGAffineTransform(translationX: middle.x, y: middle.y)) {
                image = gradient.cropped(to: extent).composited(over: image)
            }
        }
        return image.cropped(to: extent)
    }

    /// What Auto would set for this picture, judged by how light and dark it is.
    static func automatic(for image: CIImage) -> [String: Double] {
        let side = 64
        let small = image
            .transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: .init(scaleX: Double(side) / image.extent.width, y: Double(side) / image.extent.height))
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        CIContext().render(small, toBitmap: &pixels, rowBytes: side * 4,
                           bounds: CGRect(x: 0, y: 0, width: side, height: side),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let light = stride(from: 0, to: pixels.count, by: 4).map { i in
            (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / 255
        }.sorted()
        let mean = light.reduce(0, +) / Double(light.count)
        let dark = light[light.count / 50], bright = light[light.count * 49 / 50]
        func whole(_ x: Double, _ low: Double, _ high: Double) -> Double { min(max(x, low), high).rounded() }
        let values: [Adjustment: Double] = [
            .exposure: whole((0.45 - mean) * 50, -20, 30),
            .brilliance: whole((0.5 - mean) * 60 + 12, 8, 40),
            .contrast: whole((0.85 - (bright - dark)) * 40, 4, 25),
            .blackPoint: whole(dark * 80, 2, 15),
            .vibrance: 12,
        ]
        return Dictionary(uniqueKeysWithValues: values.filter { $0.value != 0 }.map { ($0.key.rawValue, $0.value) })
    }
}
