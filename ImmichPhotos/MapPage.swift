import MapKit
import SwiftUI

/// Photos taken close together, shown as one pin.
struct PhotoSpot: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    /// Oldest first, as everywhere else.
    let items: [LibraryItem]

    /// Groups what lies within the region into cells about the size of a pin.
    static func group(_ items: [LibraryItem], in region: MKCoordinateRegion) -> [PhotoSpot] {
        let tall = max(region.span.latitudeDelta / 9, 0.00002)
        let wide = max(region.span.longitudeDelta / 5, 0.00002)
        var cells: [String: [LibraryItem]] = [:]
        for item in items {
            guard let latitude = item.latitude, let longitude = item.longitude,
                  abs(latitude - region.center.latitude) < region.span.latitudeDelta,
                  abs(longitude - region.center.longitude) < region.span.longitudeDelta else { continue }
            cells["\(Int((latitude / tall).rounded(.down))):\(Int((longitude / wide).rounded(.down)))", default: []]
                .append(item)
        }
        return cells.values.compactMap { photos in
            guard let cover = photos.last, let latitude = cover.latitude, let longitude = cover.longitude else { return nil }
            return PhotoSpot(id: cover.id, coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                             items: photos)
        }
    }

    /// Where most photos were taken, so that one far trip doesn't zoom the map out to the whole world.
    static func home(of items: [LibraryItem]) -> MKCoordinateRegion? {
        func cell(_ item: LibraryItem) -> (Int, Int)? {
            guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
            return (Int((latitude / 6).rounded(.down)), Int((longitude / 6).rounded(.down)))
        }
        var counts: [String: (Int, (Int, Int))] = [:]
        for item in items {
            guard let at = cell(item) else { continue }
            counts["\(at.0):\(at.1)", default: (0, at)].0 += 1
        }
        guard let busiest = counts.values.max(by: { $0.0 < $1.0 })?.1 else { return nil }
        return bounds(of: items.filter {
            guard let at = cell($0) else { return false }
            return abs(at.0 - busiest.0) <= 1 && abs(at.1 - busiest.1) <= 1
        })
    }

    /// The smallest region holding every one of these photos that has a place.
    static func bounds(of items: [LibraryItem]) -> MKCoordinateRegion? {
        let latitudes = items.compactMap { $0.longitude == nil ? nil : $0.latitude }
        let longitudes = items.compactMap { $0.latitude == nil ? nil : $0.longitude }
        guard let south = latitudes.min(), let north = latitudes.max(),
              let west = longitudes.min(), let east = longitudes.max() else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            // Room around the outermost pins, which stand above their places.
            span: MKCoordinateSpan(latitudeDelta: min(max((north - south) * 1.9, 0.08), 170),
                                   longitudeDelta: min(max((east - west) * 1.6, 0.08), 350)))
    }
}

/// A photo in a white frame pointing at its place, with how many are there.
private struct SpotPin: View {
    let spot: PhotoSpot
    let client: ImmichClient
    var side: CGFloat = 64

    var body: some View {
        VStack(spacing: -1) {
            Color(.secondarySystemBackground)
                .frame(width: side, height: side)
                .overlay {
                    if let cover = spot.items.last {
                        Thumbnail(item: cover, client: client, pixels: 220).allowsHitTesting(false)
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomLeading) {
                    if spot.items.count > 1 {
                        Text(spot.items.count.formatted())
                            .font(.footnote.bold())
                            .fixedSize()
                            .foregroundStyle(.white)
                            .shadow(color: .black, radius: 2)
                            .padding(5)
                    }
                }
                .padding(3)
                .background(.white, in: .rect(cornerRadius: 13))
            Path { path in
                path.addLines([.zero, CGPoint(x: 16, y: 0), CGPoint(x: 8, y: 8)])
                path.closeSubpath()
            }
            .fill(.white)
            .frame(width: 16, height: 8)
        }
        .shadow(radius: 4, y: 2)
    }
}

/// The map as it appears on the Collections page.
struct MapCard: View {
    let items: [LibraryItem]
    let client: ImmichClient
    let region: MKCoordinateRegion
    let open: () -> Void

    var body: some View {
        Map(initialPosition: .region(region), interactionModes: []) {
            ForEach(PhotoSpot.group(items, in: region)) { spot in
                Annotation("", coordinate: spot.coordinate, anchor: .bottom) {
                    SpotPin(spot: spot, client: client, side: 44)
                }
            }
        }
        .frame(height: 220)
        .allowsHitTesting(false)
        .clipShape(.rect(cornerRadius: 22))
        .overlay {
            Button(action: open) { Color.clear.contentShape(.rect) }
                .accessibilityLabel("Open Map")
        }
        .padding(.horizontal)
        // A new region only takes hold on a new map.
        .id("\(region.center.latitude),\(region.center.longitude),\(region.span.latitudeDelta)")
    }
}

struct MapPage: View {
    let store: LibraryStore
    let client: ImmichClient
    let open: (CollectionPlace) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var position = MapCameraPosition.automatic
    @State private var region: MKCoordinateRegion?
    @State private var spots: [PhotoSpot] = []
    @State private var satellite = false

    var body: some View {
        Map(position: $position) {
            ForEach(spots) { spot in
                Annotation("", coordinate: spot.coordinate, anchor: .bottom) {
                    Button { open(.spot(ids: spot.items.map(\.id))) } label: { SpotPin(spot: spot, client: client) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(spot.items.count) photos")
                }
            }
        }
        .mapStyle(satellite ? .hybrid : .standard)
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
            regroup()
        }
        .overlay(alignment: .topLeading) {
            button("chevron.backward", "Back") { dismiss() }
        }
        .overlay(alignment: .topTrailing) {
            button(satellite ? "map.fill" : "globe.europe.africa.fill",
                   satellite ? "Standard Map" : "Satellite Map") { satellite.toggle() }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .onAppear {
            guard region == nil, let all = PhotoSpot.home(of: store.items) else { return }
            region = all
            position = .region(all)
            regroup()
        }
        .onChange(of: store.items.count) { regroup() }
    }

    private func regroup() {
        if let region { spots = PhotoSpot.group(store.items, in: region) }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.primary)
        .padding(.horizontal)
        .accessibilityLabel(label)
    }
}
