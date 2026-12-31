import ImageIO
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

/// What the info panel knows about one photo, wherever it is stored.
struct PhotoInfo {
    var name: String?
    var camera: String?
    var lens: String?
    var width: Int?
    var height: Int?
    var bytes: Int?
    var iso: Int?
    var focal: Double?
    var aperture: Double?
    var shutter: String?
    var place: CLLocationCoordinate2D?
    var caption = ""

    static func load(_ item: LibraryItem, client: ImmichClient) async -> PhotoInfo {
        var info = PhotoInfo(name: PhotoDetails.fileName(of: item, client: client))
        switch item.source {
        case .server(let id):
            guard let exif = try? await client.exif(id: id) else { break }
            let camera = [exif.make, exif.model].compactMap { $0 }.joined(separator: " ")
            info.camera = camera.isEmpty ? nil : camera
            info.lens = exif.lensModel
            info.width = exif.exifImageWidth
            info.height = exif.exifImageHeight
            info.bytes = exif.fileSizeInByte
            info.iso = exif.iso
            info.focal = exif.focalLength
            info.aperture = exif.fNumber
            info.shutter = exif.exposureTime
            if let latitude = exif.latitude, let longitude = exif.longitude {
                info.place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            }
            info.caption = exif.description ?? ""
        case .device(let asset):
            info.width = asset.pixelWidth
            info.height = asset.pixelHeight
            info.place = asset.location?.coordinate
            guard !item.isVideo, let data = await imageData(asset) else { break }
            info.bytes = data.count
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { break }
            let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any]
            info.camera = tiff?[kCGImagePropertyTIFFModel] as? String
            info.lens = exif?[kCGImagePropertyExifLensModel] as? String
            info.iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
            info.focal = exif?[kCGImagePropertyExifFocalLength] as? Double
            info.aperture = exif?[kCGImagePropertyExifFNumber] as? Double
            if let time = exif?[kCGImagePropertyExifExposureTime] as? Double, time > 0 {
                info.shutter = time < 1 ? "1/\(Int((1 / time).rounded()))" : time.formatted()
            }
        }
        return info
    }

    private static func imageData(_ asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                done.resume(returning: data)
            }
        }
    }
}

/// The details under the photo, as in Photos: the picture slides up and the cards scroll with it.
struct InfoPanel: View {
    let item: LibraryItem
    let client: ImmichClient
    /// Changes when the date or place was edited, to read the details again.
    let version: Int
    /// Set by the info button, so that closing slides back like every other way out.
    let closing: Bool
    /// Where the photo was before the panel opened.
    let resting: CGRect
    let adjustDate: () -> Void
    let adjustLocation: () -> Void
    let close: () -> Void

    @State private var info: PhotoInfo
    @State private var image: UIImage?
    @State private var raised = false
    @State private var caption = ""
    @FocusState private var writing: Bool
    @State private var scroll = ScrollPosition()

    init(item: LibraryItem, client: ImmichClient, version: Int, closing: Bool, resting: CGRect,
         adjustDate: @escaping () -> Void, adjustLocation: @escaping () -> Void, close: @escaping () -> Void) {
        self.item = item
        self.client = client
        self.version = version
        self.closing = closing
        self.resting = resting
        self.adjustDate = adjustDate
        self.adjustLocation = adjustLocation
        self.close = close
        _info = State(initialValue: PhotoInfo(name: PhotoDetails.fileName(of: item, client: client)))
    }

    var body: some View {
        GeometryReader { proxy in
            let full = min(proxy.size.width / item.aspect, proxy.size.height)
            let shown = min(full, proxy.size.height * 0.56)
            ScrollView {
                VStack(spacing: 10) {
                    picture
                        .frame(width: raised ? proxy.size.width : resting.width,
                               height: raised ? shown : resting.height)
                        .clipped()
                        .frame(width: proxy.size.width)
                        .padding(.top, raised ? 0 : resting.minY)
                        .onTapGesture(perform: dismiss)
                    cards
                        // Text that loads mid-slide then travels with its card.
                        .geometryGroup()
                        .padding(.horizontal, 16)
                        .opacity(raised ? 1 : 0)
                }
                .padding(.bottom, 110)
            }
            .scrollPosition($scroll)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            // Pulling past the top puts the photo back.
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < -60 } action: { _, pulled in
                if pulled { dismiss() }
            }
        }
        .background(Color(.systemBackground))
        .ignoresSafeArea(.container)
        .onAppear { withAnimation(.spring(duration: 0.3)) { raised = true } }
        .task(id: "\(item.id) \(item.date) \(version)") {
            info = await PhotoInfo.load(item, client: client)
            caption = info.caption
        }
        // Replace the thumbnail with a sharp picture.
        .task(id: item.id) {
            switch item.source {
            case .server(let id):
                if !item.isVideo, let data = try? await client.thumbnail(id: id, size: "preview") {
                    image = UIImage(data: data)
                }
            case .device(let asset):
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .highQualityFormat
                let sharp: UIImage? = await withCheckedContinuation { done in
                    PHImageManager.default().requestImage(
                        for: asset, targetSize: CGSize(width: 2000, height: 2000),
                        contentMode: .aspectFit, options: options
                    ) { image, _ in done.resume(returning: image) }
                }
                if let sharp { image = sharp }
            }
        }
        .onChange(of: closing) { _, closing in
            if closing { dismiss() }
        }
        .onDisappear(perform: saveCaption)
    }

    private func dismiss() {
        saveCaption()
        writing = false
        withAnimation(.spring(duration: 0.3)) {
            scroll.scrollTo(edge: .top)
            raised = false
        } completion: {
            close()
        }
    }

    private func saveCaption() {
        guard case .server(let id) = item.source, caption != info.caption else { return }
        info.caption = caption
        let text = caption
        Task { try? await client.setCaption(id: id, text) }
    }

    @ViewBuilder private var picture: some View {
        if let image = image ?? Thumbnail.cached(item.id) {
            Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.contentShape(.rect)
        } else {
            Color.clear
        }
    }

    private var cards: some View {
        VStack(spacing: 10) {
            // Only Immich has a place to keep a caption.
            TextField("Add a Caption", text: $caption)
                .focused($writing)
                .submitLabel(.done)
                .onSubmit(saveCaption)
                .disabled(item.isOnDevice)
                .card()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(item.date.formatted(.dateTime.weekday(.wide))) • \(item.date.formatted(.dateTime.day().month(.abbreviated).year())) • \(item.date.formatted(date: .omitted, time: .shortened))")
                        .minimumScaleFactor(0.8)
                        .lineLimit(1)
                    Spacer()
                    Button("Adjust", action: adjustDate)
                }
                if let name = info.name {
                    Text(name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Divider().padding(.vertical, 10)
                HStack {
                    Text(info.camera ?? "No camera information")
                    Spacer()
                    if let type = info.name?.split(separator: ".").last {
                        Text(type.uppercased().replacingOccurrences(of: "JPG", with: "JPEG"))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: .capsule)
                    }
                }
                Divider().padding(.vertical, 10)
                Group {
                    Text(info.lens ?? "No lens information")
                    Text(measurements)
                }
                .foregroundStyle(.secondary)
                Divider().padding(.vertical, 10)
                HStack(spacing: 0) {
                    exposure(info.iso.map { "ISO \($0)" })
                    Divider()
                    exposure(info.focal.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) mm" })
                    Divider()
                    exposure(info.aperture.map { "ƒ\($0.formatted(.number.precision(.fractionLength(0...2))))" })
                    Divider()
                    exposure(info.shutter.map { "\($0) s" })
                }
                .frame(height: 18)
            }
            .font(.subheadline)
            .card()

            if let place = info.place {
                VStack(alignment: .leading, spacing: 8) {
                    Map(initialPosition: .region(MKCoordinateRegion(
                        center: place, latitudinalMeters: 1500, longitudinalMeters: 1500)), interactionModes: []) {
                        Marker("", coordinate: place).tint(.blue)
                    }
                    .id("\(place.latitude) \(place.longitude)")
                    .frame(height: 140)
                    .clipShape(.rect(cornerRadius: 10))
                    Button("Adjust", action: adjustLocation)
                }
                .card()
            } else {
                Button("Add a location…", action: adjustLocation)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            }

            // Keywords aren't built yet.
            Button("Add Keywords") {}
                .disabled(true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()

            Label(item.isOnDevice ? "Stored on this iPhone" : "Saved in Immich",
                  systemImage: item.isOnDevice ? "iphone" : "cloud")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        }
    }

    private var measurements: String {
        var parts: [String] = []
        if let width = info.width, let height = info.height {
            let megapixels = max(Int((Double(width * height) / 1_000_000).rounded()), 1)
            parts += ["\(megapixels) MP", "\(width) × \(height)"]
        }
        if let bytes = info.bytes { parts.append(bytes.formatted(.byteCount(style: .file))) }
        return parts.joined(separator: " • ")
    }

    private func exposure(_ value: String?) -> some View {
        Text(value ?? "-")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }
}

private extension View {
    func card() -> some View {
        padding(14).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }
}
