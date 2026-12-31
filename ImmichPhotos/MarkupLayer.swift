import CoreImage
import PaperKit
import SwiftUI

/// Drawings, text and shapes on top of a photo, kept on the whole uncropped picture.
struct MarkupLayer: Codable, Equatable {
    var data: Data
    /// How the picture was turned and flipped when this was drawn.
    var turns: Int
    var mirrored: Bool

    /// The space marks are placed in: the picture, its long side 800 units.
    static func canvas(for picture: CGSize) -> CGSize {
        let scale = 800 / max(picture.width, picture.height, 1)
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }

    /// The marks, moved along if the picture has been turned or flipped since.
    func marks(on canvas: CGSize, turns now: Int, mirrored flipped: Bool) -> PaperMarkup? {
        guard var marks = try? PaperMarkup(dataRepresentation: data) else { return nil }
        let old = marks.bounds.size
        guard old.width > 0, old.height > 0 else { return nil }
        var before = EditRecipe(), after = EditRecipe()
        (before.turns, before.mirrored) = (turns, mirrored)
        (after.turns, after.mirrored) = (now, flipped)
        // Where three corners end up says it all.
        let a = after.turned(before.unturned(CGPoint(x: 0, y: 0)))
        let b = after.turned(before.unturned(CGPoint(x: 1, y: 0)))
        let c = after.turned(before.unturned(CGPoint(x: 0, y: 1)))
        marks.transformContent(CGAffineTransform(
            a: (b.x - a.x) * canvas.width / old.width, b: (b.y - a.y) * canvas.height / old.width,
            c: (c.x - a.x) * canvas.width / old.height, d: (c.y - a.y) * canvas.height / old.height,
            tx: a.x * canvas.width, ty: a.y * canvas.height))
        marks.bounds = CGRect(origin: .zero, size: canvas)
        return marks
    }

    /// The marks on a clear picture of this size, ready to lay over the photo.
    @MainActor
    func overlay(size: CGSize, turns: Int, mirrored: Bool) async -> CIImage? {
        let canvas = Self.canvas(for: size)
        guard let marks = marks(on: canvas, turns: turns, mirrored: mirrored) else { return nil }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // PaperKit draws from the top left.
        context.translateBy(x: 0, y: size.height)
        // It draws one unit per point, so the context does the enlarging.
        context.scaleBy(x: size.width / canvas.width, y: -size.height / canvas.height)
        await marks.draw(in: context, frame: CGRect(origin: .zero, size: canvas))
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
