import MapKit
import Photos
import SwiftUI

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

enum PhotoDetails {
    static func place(of item: LibraryItem, client: ImmichClient) async -> String? {
        switch item.source {
        case .device(let asset):
            guard let location = asset.location,
                  let request = MKReverseGeocodingRequest(location: location) else { return nil }
            return try? await request.mapItems.first?.addressRepresentations?.cityName
        case .server(let id):
            return try? await client.exif(id: id)?.city
        }
    }

    /// Writes the original file to a temporary folder so it can be shared.
    static func exportFile(of item: LibraryItem, client: ImmichClient) async throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch item.source {
        case .device(let asset):
            let resources = PHAssetResource.assetResources(for: asset)
            let wanted: PHAssetResourceType = item.isVideo ? .video : .photo
            guard let resource = resources.first(where: { $0.type == wanted }) ?? resources.first else {
                throw ImmichError(errorDescription: "This photo has no file to share.")
            }
            let url = folder.appending(path: resource.originalFilename)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
            return url
        case .server(let id):
            let name = fileName(of: item, client: client) ?? (item.isVideo ? "video.mov" : "photo.jpg")
            let url = folder.appending(path: name)
            try await client.original(id: id).write(to: url)
            return url
        }
    }

    static func fileName(of item: LibraryItem, client: ImmichClient) -> String? {
        switch item.source {
        case .device(let asset): PHAssetResource.assetResources(for: asset).first?.originalFilename
        case .server: item.fileName
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct InfoSheet: View {
    let item: LibraryItem
    let client: ImmichClient
    @State private var exif: ImmichExif?

    var body: some View {
        List {
            Section {
                Text(item.date.formatted(date: .complete, time: .shortened)).font(.headline)
                if let name = PhotoDetails.fileName(of: item, client: client) {
                    LabeledContent("File", value: name)
                }
                LabeledContent("Stored", value: item.isOnDevice ? "On this iPhone" : "Only on Immich")
                if case .device(let asset) = item.source {
                    LabeledContent("Size", value: "\(asset.pixelWidth) × \(asset.pixelHeight)")
                }
            }
            if let exif {
                Section {
                    row("Camera", [exif.make, exif.model].compactMap { $0 }.joined(separator: " "))
                    row("Lens", exif.lensModel)
                    if let width = exif.exifImageWidth, let height = exif.exifImageHeight {
                        row("Size", "\(width) × \(height)")
                    }
                    row("File size", exif.fileSizeInByte.map { $0.formatted(.byteCount(style: .file)) })
                    row("Aperture", exif.fNumber.map { "ƒ\($0.formatted())" })
                    row("Shutter", exif.exposureTime.map { "\($0) s" })
                    row("ISO", exif.iso.map(String.init))
                    row("Place", [exif.city, exif.country].compactMap { $0 }.joined(separator: ", "))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            if case .server(let id) = item.source { exif = try? await client.exif(id: id) }
        }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(title, value: value) }
    }
}
