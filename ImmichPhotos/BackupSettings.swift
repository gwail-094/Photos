import Photos
import SwiftUI

struct BackupSettings: View {
    let store: LibraryStore

    private let backup = Backup.shared
    @AppStorage(Backup.Key.enabled) private var enabled = false
    @AppStorage(Backup.Key.cellularPhotos) private var cellularPhotos = false
    @AppStorage(Backup.Key.cellularVideos) private var cellularVideos = false
    @AppStorage(Backup.Key.unlimited) private var unlimited = false
    @AppStorage(Backup.Key.everything) private var everything = true
    @AppStorage(Backup.Key.syncAlbums) private var syncAlbums = false
    @State private var albums: [PHAssetCollection] = []
    @State private var chosen = Backup.shared.albums
    @State private var organizing = false

    var body: some View {
        List {
            Section {
                Toggle("Back Up to Immich", isOn: $enabled)
            } footer: {
                Text(enabled ? status : "Copies this iPhone's photos and videos to your Immich server.")
            }
            Section("Network") {
                Toggle(isOn: $cellularVideos) {
                    label("Videos", "Use cellular data to back up videos")
                }
                Toggle(isOn: $cellularPhotos) {
                    label("Photos", "Use cellular data to back up photos")
                }
                Toggle(isOn: $unlimited) {
                    label("Unlimited Updates", "Also use cellular data while iPhoto is closed")
                }
                .disabled(!cellularPhotos && !cellularVideos)
            }
            Section {
                Toggle("Back Up Everything", isOn: $everything)
                if !everything {
                    ForEach(albums, id: \.localIdentifier) { album in
                        row(album)
                    }
                }
            } header: {
                Text("Albums")
            } footer: {
                if !everything {
                    Text(albums.isEmpty ? "This iPhone has no albums." : "Only the ticked albums are backed up.")
                }
            }
            Section {
                Toggle(isOn: $syncAlbums) {
                    label("Sync Albums", "Put backed up photos into Immich albums named like your iPhone's")
                }
                if syncAlbums {
                    Button {
                        organizing = true
                        Task {
                            await backup.organizeNow(store.client, known: store.matched)
                            organizing = false
                        }
                    } label: {
                        HStack {
                            label("Organize into Albums", "Do this now for photos already in Immich")
                            Spacer()
                            if organizing { ProgressView() }
                        }
                    }
                    .disabled(organizing)
                }
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task { albums = Backup.userAlbums() }
        .onChange(of: [enabled, cellularPhotos, cellularVideos, everything, syncAlbums]) { restart() }
        .onChange(of: chosen) {
            backup.albums = chosen
            restart()
        }
    }

    private var status: String {
        if let problem = backup.problem { return problem }
        if backup.waitingForWifi { return "Waiting for Wi-Fi." }
        if backup.running { return "Backing up, \(backup.remaining.formatted()) left." }
        return backup.remaining > 0 ? "\(backup.remaining.formatted()) left to back up." : "Everything is backed up."
    }

    /// Begins again, so that a change takes hold at once.
    private func restart() {
        backup.stop()
        Task {
            await backup.finished()
            backup.start(store.client, known: store.matched)
        }
    }

    private func row(_ album: PHAssetCollection) -> some View {
        let id = album.localIdentifier
        return Button {
            if chosen.remove(id) == nil { chosen.insert(id) }
        } label: {
            HStack {
                Text(album.localizedTitle ?? "Album").foregroundStyle(.primary)
                Spacer()
                if chosen.contains(id) { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(chosen.contains(id) ? .isSelected : [])
    }

    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(.primary)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
