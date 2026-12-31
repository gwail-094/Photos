import CoreImage
import ImageIO
import Photos
import UIKit

/// The unedited picture to work on, and where the result goes.
@MainActor
struct EditSource {
    let image: CIImage
    /// What was already applied to it.
    let recipe: EditRecipe
    private var input: PHContentEditingInput?

    private static let format = "com.arditsejdiu.ImmichPhotos.crop"
    private static let context = CIContext()

    static func load(_ item: LibraryItem, client: ImmichClient) async throws -> EditSource {
        let failed = ImmichError(errorDescription: "This photo couldn't be opened for editing.")
        switch item.source {
        case .server(let id):
            let data = try await client.original(id: id, edited: false)
            guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { throw failed }
            let edits = try await client.edits(of: id)
            let recipe = EditRecipe(immich: edits, width: Int(image.extent.width), height: Int(image.extent.height))
            return EditSource(image: image, recipe: recipe)
        case .device(let asset):
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            // Saying yes to our own edits gets us the photo from before them.
            options.canHandleAdjustmentData = { $0.formatIdentifier == format }
            let input: PHContentEditingInput? = await withCheckedContinuation { done in
                asset.requestContentEditingInput(with: options) { input, _ in done.resume(returning: input) }
            }
            guard let input, let url = input.fullSizeImageURL,
                  let image = CIImage(contentsOf: url)?.oriented(forExifOrientation: input.fullSizeImageOrientation)
            else { throw failed }
            var recipe = EditRecipe()
            if let data = input.adjustmentData, data.formatIdentifier == format,
               let saved = try? JSONDecoder().decode(EditRecipe.self, from: data.data) {
                recipe = saved
            }
            return EditSource(image: image, recipe: recipe, input: input)
        }
    }

    /// Faces' red eyes, found and darkened by Core Image.
    static func withoutRedEye(_ image: CIImage) -> CIImage {
        image.autoAdjustmentFilters(options: [.enhance: false, .redEye: true]).reduce(image) { result, filter in
            filter.setValue(result, forKey: kCIInputImageKey)
            return filter.outputImage ?? result
        }
    }

    /// The finished picture at full size, red eye and markup included.
    private func finished(_ recipe: EditRecipe) async -> CIImage {
        let base = recipe.redEye == true ? Self.withoutRedEye(image) : image
        let size = recipe.turns % 2 == 1 ? CGSize(width: image.extent.height, height: image.extent.width) : image.extent.size
        let marks = await recipe.markup?.overlay(size: size, turns: recipe.turns, mirrored: recipe.mirrored)
        return recipe.apply(to: base, marks: marks)
    }

    /// Adds the result as a photo of its own.
    func duplicate(_ recipe: EditRecipe, of item: LibraryItem, store: LibraryStore, client: ImmichClient) async throws {
        let data = try Self.jpeg(await finished(recipe), from: image, caption: recipe.caption)
        if item.isOnDevice {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
                request.creationDate = item.date
            }
            await store.reloadDevice()
        } else {
            let name = ((item.fileName ?? "photo") as NSString).deletingPathExtension + "_edited.jpg"
            try await client.upload(data, named: name, taken: item.date)
            await store.loadServer()
        }
    }

    /// A JPEG of the result with the camera details of the source.
    private static func jpeg(_ result: CIImage, from source: CIImage, caption: String?) throws -> Data {
        // The pixels are already upright, so the old rotation tag has to go.
        var details = source.properties
        details[kCGImagePropertyOrientation as String] = 1
        if var tiff = details[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            details[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if let caption {
            var tiff = details[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            tiff[kCGImagePropertyTIFFImageDescription as String] = caption
            details[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        guard let data = context.jpegRepresentation(
            of: result.settingProperties(details),
            colorSpace: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        ) else { throw ImmichError(errorDescription: "The edited photo couldn't be made.") }
        return data
    }

    static func picture(_ image: CIImage) -> UIImage? {
        context.createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
    }

    /// Saves without touching the uploaded or original file, so it can be undone.
    func save(_ recipe: EditRecipe, of item: LibraryItem, store: LibraryStore, client: ImmichClient) async throws {
        let full = await finished(recipe)
        switch item.source {
        // Immich can't keep straighten or perspective as an edit, so the result becomes a new photo.
        case .server where !recipe.fitsImmich:
            let data = try Self.jpeg(full, from: image, caption: recipe.caption)
            let name = ((item.fileName ?? "photo") as NSString).deletingPathExtension + "_edited.jpg"
            try await client.upload(data, named: name, taken: item.date)
            await store.loadServer()
            return
        case .server(let id):
            try await client.setEdits(recipe.immichEdits(width: Int(image.extent.width),
                                                         height: Int(image.extent.height)), of: id)
            let shrink = min(1, 2000 / max(full.extent.width, full.extent.height))
            Thumbnail.edited[item.id] = Self.picture(full.transformed(by: .init(scaleX: shrink, y: shrink)))
            await store.setServerShape(width: Int(full.extent.width), height: Int(full.extent.height),
                                       edited: recipe != EditRecipe(), for: id)
        case .device(let asset):
            var output: PHContentEditingOutput?
            if recipe != EditRecipe(), let input {
                let made = PHContentEditingOutput(contentEditingInput: input)
                // Photos allows about 2 MB of edit data. Past that the next edit starts from the result.
                let kept = try JSONEncoder().encode(recipe)
                let fits = kept.count < 1_900_000
                made.adjustmentData = PHAdjustmentData(formatIdentifier: fits ? Self.format : Self.format + ".flat",
                                                       formatVersion: "1", data: fits ? kept : Data())
                // Ask for JPEG: by default iOS expects the format of the original.
                try Self.jpeg(full, from: image, caption: recipe.caption).write(to: made.renderedContentURL(for: .jpeg))
                output = made
            }
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetChangeRequest(for: asset)
                if let output { request.contentEditingOutput = output } else { request.revertAssetContentToOriginal() }
            }
            await store.reloadDevice()
        }
        store.edited(item)
        // Its Immich copy follows where Immich can do the same.
        if item.isOnDevice, let twin = item.twin, recipe.fitsImmich {
            let size = image.extent.size
            do {
                try await client.setEdits(recipe.immichEdits(width: Int(size.width), height: Int(size.height)), of: twin)
            } catch {
                throw ImmichError(errorDescription: "Saved on this iPhone, but not in Immich. \(error.localizedDescription)")
            }
        }
    }
}
