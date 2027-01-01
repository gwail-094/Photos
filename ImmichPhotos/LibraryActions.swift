import CoreLocation
import Photos
import UIKit
import UniformTypeIdentifiers

struct Album: Identifiable {
    let id: String
    let name: String
}

/// What the long-press menu does to a single photo.
extension LibraryStore {
    func loadAlbums() async {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var device: [Album] = []
        result.enumerateObjects { album, _, _ in
            device.append(Album(id: album.localIdentifier, name: album.localizedTitle ?? "Album"))
        }
        deviceAlbums = device
        // Without the album.read permission the Immich list simply stays empty.
        serverAlbums = ((try? await client.albums()) ?? []).map { Album(id: $0.id, name: $0.albumName) }
    }

    func copy(_ item: LibraryItem) async throws {
        let url = try await PhotoDetails.exportFile(of: item, client: client)
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        UIPasteboard.general.setData(try Data(contentsOf: url), forPasteboardType: type.identifier)
    }

    /// iPhone only: Immich rejects a second copy of the same file.
    func duplicate(_ item: LibraryItem) async throws {
        guard case .device(let asset) = item.source else { return }
        let url = try await PhotoDetails.exportFile(of: item, client: client)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: asset.mediaType == .video ? .video : .photo, fileURL: url, options: nil)
            request.creationDate = asset.creationDate
            request.location = asset.location
        }
        await reloadDevice()
    }

    /// Hides an iPhone photo, or archives one that is only on Immich.
    func hide(_ item: LibraryItem) async throws {
        if isArchived(item) { return try await unhide([item]) }
        switch item.source {
        case .device(let asset):
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).isHidden = true
            }
            await reloadDevice()
        case .server(let id):
            try await client.archive(id: id)
            await forgetServerAsset(id)
        }
    }

    /// Several at once, so that iOS only asks once.
    func hide(_ many: [LibraryItem]) async throws {
        if many.allSatisfy(isArchived) { return try await unhide(many) }
        let assets = many.compactMap { if case .device(let asset) = $0.source { asset } else { nil } }
        if !assets.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isHidden = true }
            }
            await reloadDevice()
        }
        for case .server(let id) in many.map(\.source) {
            try await client.archive(id: id)
            await forgetServerAsset(id)
        }
    }

    func add(_ item: LibraryItem, toDeviceAlbum id: String) async throws {
        guard case .device(let asset) = item.source,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: album)?.addAssets([asset] as NSArray)
        }
    }

    /// A new album goes where the photo is: on the iPhone if it is there, else on Immich.
    func createAlbum(named name: String, with item: LibraryItem) async throws {
        switch item.source {
        case .device(let asset):
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                    .addAssets([asset] as NSArray)
            }
        case .server(let id):
            try await client.createAlbum(named: name, with: id)
        }
        await loadAlbums()
    }

    private func deviceAlbum(_ id: String) -> PHAssetCollection? {
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    func rename(_ album: SearchCollection, to name: String) async throws {
        if album.onDevice {
            guard let collection = deviceAlbum(album.key) else { return }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: collection)?.title = name
            }
        } else {
            try await client.rename(album: album.key, to: name)
        }
        await loadAlbums()
    }

    /// The photos stay in the library.
    func delete(_ album: SearchCollection) async throws {
        if album.onDevice {
            guard let collection = deviceAlbum(album.key) else { return }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest.deleteAssetCollections([collection] as NSArray)
            }
        } else {
            try await client.delete(album: album.key)
        }
        await loadAlbums()
    }

    /// Adds or takes out several photos. An iPhone album takes iPhone photos, an Immich one Immich's.
    func change(_ album: SearchCollection, adding: Bool, _ items: [LibraryItem]) async throws {
        guard !items.isEmpty else { return }
        if album.onDevice {
            guard let collection = deviceAlbum(album.key) else { return }
            let assets = items.compactMap { if case .device(let asset) = $0.source { asset } else { nil } }
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCollectionChangeRequest(for: collection)
                if adding { request?.addAssets(assets as NSArray) } else { request?.removeAssets(assets as NSArray) }
            }
        } else {
            let ids = items.compactMap(\.immichID)
            if adding {
                try await client.add(ids: ids, toAlbum: album.key)
            } else {
                try await client.remove(ids: ids, fromAlbum: album.key)
            }
        }
    }

    func setDate(_ date: Date, of item: LibraryItem) async throws {
        switch item.source {
        case .device(let asset):
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).creationDate = date
            }
            await reloadDevice()
        case .server(let id):
            try await client.update(id: id, date: date)
            await setServerDate(date, for: id)
        }
    }

    func setLocation(_ place: CLLocationCoordinate2D, of item: LibraryItem) async throws {
        switch item.source {
        case .device(let asset):
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).location = CLLocation(latitude: place.latitude, longitude: place.longitude)
            }
            await reloadDevice()
        case .server(let id):
            try await client.update(id: id, latitude: place.latitude, longitude: place.longitude)
        }
    }
}
