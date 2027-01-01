import AVFoundation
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
    let urls: [URL]

    init(url: URL) { urls = [url] }
    init(urls: [URL]) { self.urls = urls }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// How far up the details are, from 0 to 1. A finger or a spring moves it.
@MainActor @Observable
final class InfoMotion {
    var progress = 0.0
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
    var keywords: [ImmichTag] = []
    var rating: Int?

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
        // Captions and keywords live in Immich, also for a photo that is on the iPhone too.
        if let id = item.immichID {
            let exif = try? await client.exif(id: id)
            info.caption = exif?.description ?? ""
            info.rating = exif?.rating
            info.keywords = (try? await client.keywords(of: id)) ?? []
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
    let store: LibraryStore
    let client: ImmichClient
    /// Changes when the date or place was edited, to read the details again.
    let version: Int
    /// Set by the info button, so that closing slides back like every other way out.
    let closing: Bool
    /// Where the photo was before the panel opened.
    let resting: CGRect
    let motion: InfoMotion
    /// Whether a finger is moving the panel right now.
    let held: Bool
    /// How round the photo is where it starts.
    let corner: CGFloat
    /// The video that is playing, which goes on playing here.
    let video: PlayerSurface.Surface?
    let adjustDate: () -> Void
    let adjustLocation: () -> Void
    let close: () -> Void
    let failed: (String) -> Void
    /// Tells the viewer the keyboard is up, so its bar gets out of the way.
    let typing: (Bool) -> Void
    /// The panel has started to slide away.
    let leaving: () -> Void

    @State private var info: PhotoInfo
    @State private var image: UIImage?
    /// The map is slow to make, so it waits until nothing is moving.
    @State private var settled = false
    @State private var leavingNow = false
    /// How far the list is pulled past its top.
    @State private var pull = 0.0
    @State private var caption = ""
    @State private var loaded = false
    @State private var choosingKeywords = false
    @State private var showingMap = false
    @AppStorage("satelliteMap") private var satellite = false
    @AppStorage(Preference.ratings) private var ratings = false
    @FocusState private var writing: Bool
    @State private var scroll = ScrollPosition()

    static let sliding = Animation.spring(duration: 0.38, bounce: 0)

    init(item: LibraryItem, store: LibraryStore, client: ImmichClient, version: Int, closing: Bool, resting: CGRect,
         motion: InfoMotion, held: Bool, corner: CGFloat, video: PlayerSurface.Surface?,
         adjustDate: @escaping () -> Void, adjustLocation: @escaping () -> Void, close: @escaping () -> Void,
         failed: @escaping (String) -> Void, typing: @escaping (Bool) -> Void, leaving: @escaping () -> Void) {
        self.item = item
        self.store = store
        self.client = client
        self.version = version
        self.closing = closing
        self.resting = resting
        self.motion = motion
        self.held = held
        self.corner = corner
        self.video = video
        self.adjustDate = adjustDate
        self.adjustLocation = adjustLocation
        self.close = close
        self.failed = failed
        self.typing = typing
        self.leaving = leaving
        _info = State(initialValue: PhotoInfo(name: PhotoDetails.fileName(of: item, client: client)))
    }

    var body: some View {
        GeometryReader { proxy in
            let shown = min(resting.height, proxy.size.height * 0.56)
            let way = motion.progress
            // It keeps its size and only moves. A tall one ends with its middle showing.
            let end = (shown - resting.height) / 2
            ScrollView {
                VStack(spacing: 10) {
                    // The room it takes never changes, so the cards aren't laid out again on every frame.
                    Color.clear
                        .frame(width: proxy.size.width, height: shown)
                        .overlay(alignment: .topLeading) {
                            picture
                                .overlay { if let video { MovableSurface(surface: video, holds: true) } }
                                .frame(width: resting.width, height: resting.height)
                                .clipShape(.rect(cornerRadius: corner * (1 - way)))
                                .contentShape(.rect)
                                .onTapGesture(perform: dismiss)
                                .offset(x: resting.minX, y: resting.minY * (1 - way) + end * way)
                        }
                        // Cut off where the cards begin.
                        .mask(alignment: .top) {
                            Rectangle().frame(height: shown + (proxy.size.height - shown) * (1 - way))
                        }
                        // The faces sit in the photo's corner, once it has arrived.
                        .overlay(alignment: .bottomLeading) {
                            FaceCircles(item: item, store: store)
                                // Its place is there before the faces are, and one that loads
                                // mid-slide then travels with the photo.
                                .frame(height: 36)
                                .geometryGroup()
                                .padding(.leading, max(resting.minX, 0) + 12)
                                .padding(.bottom, 10)
                                // In the photo's corner all the way there and back.
                                .offset(y: (min(resting.maxY, proxy.size.height) - shown) * (1 - way))
                                .opacity(way)
                        }
                        .zIndex(1)
                    cards
                        // Text that loads mid-slide then travels with its card.
                        .geometryGroup()
                        .padding(.horizontal, 16)
                        .offset(y: (proxy.size.height - shown) * (1 - way))
                        .opacity(min(way * 1.6, 1))
                }
                .padding(.bottom, 110)
            }
            .scrollPosition($scroll)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            // Pulling past the top and letting go puts the photo back.
            .onScrollGeometryChange(for: Double.self) { -($0.contentOffset.y + $0.contentInsets.top) } action: { _, value in
                pull = value
            }
            .onScrollPhaseChange { old, new in
                if old == .interacting && new != .interacting && pull > 50 { dismiss() }
            }
        }
        .background(Color(.systemBackground).opacity(motion.progress))
        .ignoresSafeArea(.container)
        .onAppear {
            // A finger pulling it up sets the pace itself.
            if !held { withAnimation(Self.sliding) { motion.progress = 1 } }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 0.2)) { settled = true }
        }
        .task(id: "\(item.id) \(item.date) \(version)") {
            info = await PhotoInfo.load(item, client: client)
            caption = info.caption
            loaded = true
        }
        .onChange(of: writing) { _, writing in
            typing(writing)
            if !writing { saveCaption() }
        }
        .sheet(isPresented: $choosingKeywords) {
            if let id = item.immichID {
                KeywordSheet(client: client, asset: id, applied: info.keywords) { info.keywords = $0 }
            }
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
        .onDisappear {
            typing(false)
            saveCaption()
        }
    }

    private func dismiss() {
        guard !leavingNow else { return }
        leavingNow = true
        leaving()
        saveCaption()
        writing = false
        withAnimation(Self.sliding) {
            scroll.scrollTo(edge: .top)
            motion.progress = 0
        } completion: {
            close()
        }
    }

    private func saveCaption() {
        guard loaded, let id = item.immichID, caption != info.caption else { return }
        let before = info.caption
        info.caption = caption
        let text = caption
        Task {
            do { try await client.setCaption(id: id, text) } catch {
                info.caption = before
                failed("The caption wasn't saved. \(error.localizedDescription)")
            }
        }
    }

    @ViewBuilder private var picture: some View {
        // The viewer's picture is already sharp, so nothing changes as it starts to move.
        // A large one can take a few frames to draw, so the small one sits underneath from the first.
        Color.clear
            .overlay {
                if let small = Thumbnail.cached(item.id) {
                    Image(uiImage: small).resizable().scaledToFill()
                }
            }
            .overlay {
                if let image = image ?? Sharp.picture(item.id) {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .contentShape(.rect)
    }

    private var cards: some View {
        VStack(spacing: 10) {
            // Only Immich has a place to keep a caption.
            TextField(item.immichID == nil ? "Captions need the photo in Immich" : "Add a Caption", text: $caption)
                .focused($writing)
                .submitLabel(.done)
                .onSubmit(saveCaption)
                .disabled(item.immichID == nil || !loaded)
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
                    Color(.tertiarySystemBackground)
                        .frame(height: 140)
                        .overlay {
                            if settled {
                                Map(initialPosition: .region(MKCoordinateRegion(
                                    center: place, latitudinalMeters: 1500, longitudinalMeters: 1500)),
                                    interactionModes: [])
                                .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard)
                                .id("\(place.latitude) \(place.longitude)")
                            }
                        }
                        .clipShape(.rect(cornerRadius: 10))
                        // The map is centred on the photo's place, so the pin's tip goes in the middle.
                        .overlay {
                            if settled { PlacePin().offset(y: -21).allowsHitTesting(false) }
                        }
                        .overlay {
                            Color.clear
                                .contentShape(.rect)
                                .onTapGesture { showingMap = true }
                                .accessibilityLabel("Show Map")
                                .accessibilityAddTraits(.isButton)
                        }
                        .overlay(alignment: .topTrailing) {
                            Button { satellite.toggle() } label: {
                                Image(systemName: satellite ? "map.fill" : "globe.europe.africa.fill")
                                    .frame(width: 36, height: 36)
                                    .contentShape(.circle)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .padding(8)
                            .accessibilityLabel(satellite ? "Show Standard Map" : "Show Satellite Map")
                        }
                    Button("Adjust", action: adjustLocation)
                }
                .card()
                .fullScreenCover(isPresented: $showingMap) {
                    FullMap(place: place, title: item.city ?? item.date.formatted(date: .abbreviated, time: .shortened))
                }
            } else {
                Button("Add a location…", action: adjustLocation)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            }

            Button { choosingKeywords = true } label: {
                Text(info.keywords.isEmpty ? "Add Keywords" : info.keywords.map(\.value).joined(separator: ", "))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .disabled(item.immichID == nil || !loaded)
            .card()

            if ratings && item.immichID != nil { stars }

            Label(!item.isOnDevice ? "Saved in Immich" : item.twin == nil ? "Stored on this iPhone" : "On this iPhone and in Immich",
                  systemImage: item.isOnDevice ? "iphone" : "cloud")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        }
    }

    /// Pressing the rating it already has takes it away.
    private var stars: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button { rate(info.rating == star ? nil : star) } label: {
                    Image(systemName: star <= (info.rating ?? 0) ? "star.fill" : "star")
                        .font(.title3)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(.rect)
                }
                .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                .accessibilityAddTraits(star == info.rating ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .disabled(!loaded)
        .card()
    }

    private func rate(_ rating: Int?) {
        guard let id = item.immichID else { return }
        let before = info.rating
        info.rating = rating
        Task {
            do { try await client.setRating(id: id, rating) } catch {
                info.rating = before
                failed("The rating wasn't saved. \(error.localizedDescription)")
            }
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

private struct PlacePin: View {
    var body: some View {
        VStack(spacing: -3) {
            Image(systemName: "mappin")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.blue, in: .circle)
                .overlay { Circle().stroke(.white, lineWidth: 2) }
            Path { path in
                path.addLines([.zero, CGPoint(x: 12, y: 0), CGPoint(x: 6, y: 11)])
                path.closeSubpath()
            }
            .fill(.blue)
            .frame(width: 12, height: 11)
        }
        .shadow(radius: 3, y: 1)
        .accessibilityLabel("Photo Location")
    }
}

/// The photo's pin on a map that fills the screen.
struct FullMap: View {
    let place: CLLocationCoordinate2D
    let title: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("satelliteMap") private var satellite = false
    /// Counts the map's movements.
    @State private var moves = 0

    var body: some View {
        NavigationStack {
            MapReader { map in
                Map(initialPosition: .region(MKCoordinateRegion(center: place, latitudinalMeters: 1500,
                                                                longitudinalMeters: 1500)))
                    .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard)
                    .mapControls {
                        MapCompass()
                        MapScaleView()
                    }
                    .onMapCameraChange(frequency: .continuous) { moves += 1 }
                    // Our own pin: the system's doesn't draw on this map.
                    .overlay {
                        GeometryReader { area in
                            let origin = area.frame(in: .global).origin
                            // Read, so that the pin is placed again whenever the map moves.
                            if moves > 0, let point = map.convert(place, to: .global) {
                                PlacePin()
                                    .position(x: point.x - origin.x, y: point.y - origin.y - 21)
                            }
                        }
                        .allowsHitTesting(false)
                    }
            }
            .safeAreaInset(edge: .bottom) {
                Picker("Map style", selection: $satellite) {
                    Text("Map").tag(false)
                    Text("Satellite").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(6)
                .glassEffect()
                .padding(.horizontal, 60)
                .padding(.bottom, 8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward") { dismiss() }
                }
            }
        }
    }
}
