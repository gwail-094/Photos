import MapKit
import Photos
import SwiftUI

struct DateSheet: View {
    @State var date: Date
    let save: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Date & Time", selection: $date)
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("Adjust Date & Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Adjust") {
                        save(date)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Move the map until the pin sits on the right spot.
struct LocationSheet: View {
    let item: LibraryItem
    let save: (CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var position = MapCameraPosition.automatic
    @State private var center: CLLocationCoordinate2D?

    var body: some View {
        NavigationStack {
            Map(position: $position)
                .onMapCameraChange { center = $0.region.center }
                .overlay {
                    Image(systemName: "mappin")
                        .font(.largeTitle)
                        .foregroundStyle(.blue)
                        .offset(y: -17)
                        .allowsHitTesting(false)
                }
                .navigationTitle("Adjust Location")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Adjust") {
                            if let center { save(center) }
                            dismiss()
                        }
                    }
                }
                .onAppear {
                    if case .device(let asset) = item.source, let location = asset.location {
                        position = .region(MKCoordinateRegion(
                            center: location.coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000))
                    }
                }
        }
    }
}
