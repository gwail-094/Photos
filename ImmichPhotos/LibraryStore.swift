import Photos
import SwiftUI

struct LibraryItem: Identifiable {
    enum Source {
        case device(PHAsset)
        case server(String)
    }
    let id: String
    let date: Date
    let added: Date
    let source: Source
    let isVideo: Bool
    let seconds: Int
    let isFavorite: Bool
    let isEdited: Bool
    let isScreenshot: Bool
    var isScreenRecording = false
    /// Width divided by height.
    let aspect: CGFloat
    /// The Immich copy of a photo that is also on this iPhone.
    var twin: String? = nil
    /// Only set for server photos; looking it up for every iPhone photo is slow.
    var fileName: String? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    /// The city Immich knows for it. iPhone photos without an Immich copy are looked up when viewed.
    var city: String? = nil

    var isOnDevice: Bool { if case .device = source { true } else { false } }
    /// The photo in Immich, whether or not it is also on this iPhone.
    var immichID: String? { if case .server(let id) = source { id } else { twin } }
}

enum LibrarySource: String, CaseIterable {
    case all = "iPhone and Immich"
    case device = "On This iPhone"
    case serverOnly = "Only on Immich"
}

enum LibrarySort { case added, captured }

enum LibraryCategory: String {
    case favorites = "Favorites"
    case edited = "Edited"
    case notInAlbum = "Not in an Album"
    case photos = "Photos"
    case videos = "Videos"
    case screenshots = "Screenshots"

    var filledSymbol: String {
        switch self {
        case .favorites: "heart.fill"
        case .photos: "photo.fill"
        case .videos: "video.fill"
        default: symbol
        }
    }

    var symbol: String {
        switch self {
        case .favorites: "heart"
        case .edited: "slider.horizontal.3"
        case .notInAlbum: "rectangle.on.rectangle.slash"
        case .photos: "photo"
        case .videos: "video"
        case .screenshots: "camera.viewfinder"
        }
    }
}

/// Merges the iPhone's photo library with the Immich timeline.
@Observable @MainActor
final class LibraryStore: NSObject, PHPhotoLibraryChangeObserver {
    var source = LibrarySource.all { didSet { refresh() } }
    var sort = LibrarySort.captured { didSet { refresh() } }
    /// The filters switched on. Empty means "All Items".
    var categories: Set<LibraryCategory> = [] {
        didSet {
            refresh()
            if categories.contains(.notInAlbum) && !oldValue.contains(.notInAlbum) { Task { await prepare() } }
        }
    }
    var showScreenshots = true { didSet { refresh() } }
    /// What the grid and the viewer display, in the chosen order.
    private(set) var shown: [LibraryItem] = []
    private(set) var isFiltering = false

    // Filled in only when "Not in an Album" is chosen.
    private var inDeviceAlbums = Set<String>()
    private var serverNotInAlbum = Set<String>()

    private(set) var items: [LibraryItem] = [] { didSet { refresh() } }
    private(set) var isLoading = false
    private(set) var serverError: String?
    private(set) var deviceAccessDenied = false

    let client: ImmichClient
    var deviceAlbums: [Album] = []
    var serverAlbums: [Album] = []
    private var deviceAssets: [PHAsset] = []
    private var serverAssets: [ImmichAsset] = []
    // What Immich keeps out of the timeline, loaded when Hidden or Recently Deleted is opened.
    private var archivedAssets: [ImmichAsset] = []
    private var trashedAssets: [ImmichAsset] = []
    private(set) var archived: [LibraryItem] = []
    private(set) var trashed: [LibraryItem] = []

    func isArchived(_ item: LibraryItem) -> Bool { !item.isOnDevice && archived.contains { $0.id == item.id } }
    func isTrashed(_ item: LibraryItem) -> Bool { !item.isOnDevice && trashed.contains { $0.id == item.id } }

    init(client: ImmichClient) {
        self.client = client
    }

    /// Where the photo lives, as the icon in the corner of its thumbnail.
    func syncSymbol(for item: LibraryItem) -> String? {
        guard item.isOnDevice else { return "checkmark.icloud.fill" }  // only on Immich
        if item.twin != nil { return "externaldrive.fill" }             // on Immich and still on the iPhone
        if serverError != nil { return "xmark.icloud.fill" }            // Immich couldn't be checked
        return isLoading ? nil : "icloud.dashed"                        // not on Immich yet
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        deviceAccessDenied = status != .authorized && status != .limited
        if !deviceAccessDenied {
            PHPhotoLibrary.shared().register(self)
            await loadDevice()
        }
        await loadAlbums()
        await loadServer()
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.loadDevice() }
    }

    private func loadDevice() async {
        let result = PHAsset.fetchAssets(with: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        deviceAssets = assets
        await merge()
    }

    func loadServer() async {
        serverError = nil
        do {
            var all: [ImmichAsset] = []
            var cursor: String?
            repeat {
                let page = try await client.assets(cursor: cursor)
                all += page.items.filter { $0.visibility == "timeline" && !$0.isTrashed }
                cursor = page.next
                // Show the newest page straight away on the first load.
                if serverAssets.isEmpty { serverAssets = all; await merge() }
            } while cursor != nil
            serverAssets = all
            await merge()
        } catch {
            serverError = error.localizedDescription
        }
    }

    /// A photo on both the iPhone and Immich is marked in both.
    func toggleFavorite(_ item: LibraryItem) async throws {
        let favorite = !item.isFavorite
        if case .device(let asset) = item.source, asset.isFavorite != favorite {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: asset).isFavorite = favorite
            }
            await loadDevice()
        }
        if let id = item.immichID {
            try await client.setFavorite(id: id, favorite)
            await update(id) { $0.isFavorite = favorite }
        }
    }

    /// Takes several out of the favorites, asking iOS and Immich once each.
    func unfavorite(_ items: [LibraryItem]) async throws {
        let assets = items.compactMap { item -> PHAsset? in
            if case .device(let asset) = item.source, asset.isFavorite { asset } else { nil }
        }
        if !assets.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isFavorite = false }
            }
            await loadDevice()
        }
        let ids = items.compactMap(\.immichID)
        guard !ids.isEmpty else { return }
        try await client.setFavorite(ids: ids, false)
        let changed = Set(ids)
        for index in serverAssets.indices where changed.contains(serverAssets[index].id) {
            serverAssets[index].isFavorite = false
        }
        for index in archivedAssets.indices where changed.contains(archivedAssets[index].id) {
            archivedAssets[index].isFavorite = false
        }
        await merge()
    }

    /// Changes our copy of an Immich photo, wherever it is listed.
    private func update(_ id: String, _ change: (inout ImmichAsset) -> Void) async {
        if let index = serverAssets.firstIndex(where: { $0.id == id }) { change(&serverAssets[index]) }
        if let index = archivedAssets.firstIndex(where: { $0.id == id }) { change(&archivedAssets[index]) }
        if let index = trashedAssets.firstIndex(where: { $0.id == id }) { change(&trashedAssets[index]) }
        await merge()
    }

    /// iPhone photos go to Recently Deleted (iOS asks first), Immich ones to its trash.
    /// One already in the trash is deleted for good.
    func delete(_ item: LibraryItem) async throws {
        try await delete([item])
    }

    /// Several at once: iOS asks once for the iPhone's, Immich's go to its trash.
    func delete(_ many: [LibraryItem]) async throws {
        let assets = many.compactMap { if case .device(let asset) = $0.source { asset } else { nil } }
        if !assets.isEmpty {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            await loadDevice()
        }
        for item in many {
            guard case .server(let id) = item.source else { continue }
            if isTrashed(item) {
                try await client.deleteForGood(id: id)
                trashedAssets.removeAll { $0.id == id }
            } else {
                try await client.trash(id: id)
                serverAssets.removeAll { $0.id == id }
                archivedAssets.removeAll { $0.id == id }
            }
        }
        await merge()
    }

    /// Deletes photos that are already in Immich's trash, in one request. There is no way back.
    func deleteForGood(_ many: [LibraryItem]) async throws {
        let ids = many.compactMap(\.immichID)
        guard !ids.isEmpty else { return }
        try await client.deleteForGood(ids: ids)
        let gone = Set(ids)
        trashedAssets.removeAll { gone.contains($0.id) }
        await merge()
    }

    /// Takes photos back out of Immich's trash.
    func recover(_ many: [LibraryItem]) async throws {
        let ids = many.compactMap(\.immichID)
        try await client.restore(ids: ids)
        trashedAssets.removeAll { ids.contains($0.id) }
        await merge()
        await loadServer()
    }

    /// Back from Immich's archive to the timeline.
    func unhide(_ many: [LibraryItem]) async throws {
        for id in many.compactMap(\.immichID) {
            try await client.unarchive(id: id)
            archivedAssets.removeAll { $0.id == id }
        }
        await merge()
        await loadServer()
    }

    func loadPutAway(trashed: Bool) async throws {
        let assets = try await client.putAway(trashed: trashed)
        if trashed {
            trashedAssets = assets.filter(\.isTrashed)
        } else {
            archivedAssets = assets.filter { !$0.isTrashed }
        }
        await merge()
    }

    func reloadDevice() async {
        await loadDevice()
    }

    func forgetServerAsset(_ id: String) async {
        serverAssets.removeAll { $0.id == id }
        archivedAssets.removeAll { $0.id == id }
        await merge()
    }

    /// Immich applies a new date a moment after accepting it, so reloading at once
    /// would bring the old one back. Change our copy instead.
    func setServerDate(_ date: Date, for id: String) async {
        await update(id) { $0.fileCreatedAt = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    }

    /// A photo the Library tab has been asked to scroll to.
    var reveal: String?
    /// The photo that has just been scrolled to, which gives a little wiggle.
    var nudged: String?

    /// Photos kept out of Featured Photos.
    private(set) var notFeatured = Set(UserDefaults.standard.stringArray(forKey: "notFeatured") ?? [])

    func stopFeaturing(_ ids: [String]) {
        notFeatured.formUnion(ids)
        UserDefaults.standard.set(Array(notFeatured), forKey: "notFeatured")
    }

    /// Keeps every photo of the people in this one out of Featured Photos.
    func stopFeaturingPeople(in item: LibraryItem) async throws {
        guard let id = item.immichID else { return }
        let people = try await client.persons(in: id)
        guard !people.isEmpty else {
            throw ImmichError(errorDescription: "Immich hasn't recognised a person in this photo.")
        }
        var ids = [id]
        for person in people {
            ids += try await client.search("metadata", ["personIds": [person], "size": 1000])
        }
        stopFeaturing(ids)
    }

    /// Counts the edits of a photo, so that its page is made anew.
    private(set) var revisions: [String: Int] = [:]

    func edited(_ item: LibraryItem) {
        revisions[item.id, default: 0] += 1
        dismissedIDs.remove(item.id)
        UserDefaults.standard.set(Array(dismissedIDs), forKey: "editedDismissed")
        editedIDs = Array(([item.id] + editedIDs.filter { $0 != item.id }).prefix(60))
        UserDefaults.standard.set(editedIDs, forKey: "edited")
        Thumbnail.reload()
    }

    /// The new shape of an Immich photo after editing it.
    func setServerShape(width: Int, height: Int, edited: Bool, for id: String) async {
        await update(id) { (asset: inout ImmichAsset) in
            asset.width = width
            asset.height = height
            asset.isEdited = edited
        }
    }

    private func merge() async {
        items = await Self.merged(device: deviceAssets, server: serverAssets)
        archived = await Self.merged(device: [], server: archivedAssets)
        trashed = await Self.merged(device: [], server: trashedAssets)
    }

    private func refresh() {
        shown = filtered(items, source: source, categories: categories, sort: sort, screenshots: showScreenshots)
    }

    /// Narrows and orders any set of photos the way the filter menu says.
    func filtered(_ list: [LibraryItem], source: LibrarySource, categories: Set<LibraryCategory>,
                  sort: LibrarySort, screenshots: Bool) -> [LibraryItem] {
        // Media types widen each other (photos or videos); the other filters narrow.
        let types = categories.intersection([.photos, .videos, .screenshots])
        var list = list.filter { item in
            switch source {
            case .all: break
            case .device: if !item.isOnDevice { return false }
            case .serverOnly: if item.isOnDevice { return false }
            }
            if !screenshots && item.isScreenshot && !categories.contains(.screenshots) { return false }
            if categories.contains(.favorites) && !item.isFavorite { return false }
            if categories.contains(.edited) && !item.isEdited { return false }
            if categories.contains(.notInAlbum) && !isOutsideAlbums(item) { return false }
            if types.isEmpty { return true }
            return types.contains(.photos) && !item.isVideo
                || types.contains(.videos) && item.isVideo
                || types.contains(.screenshots) && item.isScreenshot
        }
        // Oldest first, like Photos.
        if sort == .added { list.sort { $0.added < $1.added } }
        return list
    }

    // MARK: Recents

    private var viewedIDs = UserDefaults.standard.stringArray(forKey: "viewed") ?? []
    private var editedIDs = UserDefaults.standard.stringArray(forKey: "edited") ?? []
    /// Edited photos that Clear took off the recent list.
    private var dismissedIDs = Set(UserDefaults.standard.stringArray(forKey: "editedDismissed") ?? [])

    struct RecentSearch: Codable, Hashable {
        let query: String
        /// The photo shown on its card.
        var cover: String?
    }

    private(set) var recentSearches = UserDefaults.standard.data(forKey: "searches")
        .flatMap { try? JSONDecoder().decode([RecentSearch].self, from: $0) } ?? []

    func searched(_ query: String, cover: String?) {
        let others = recentSearches.filter { $0.query.localizedCaseInsensitiveCompare(query) != .orderedSame }
        recentSearches = Array(([RecentSearch(query: query, cover: cover)] + others).prefix(8))
        UserDefaults.standard.set(try? JSONEncoder().encode(recentSearches), forKey: "searches")
    }

    /// iPhone photos that are known to be in Immich, as iPhone id to Immich id.
    var matched: [String: String] {
        Dictionary(items.compactMap { item in item.isOnDevice ? item.twin.map { (item.id, $0) } : nil },
                   uniquingKeysWith: { first, _ in first })
    }

    func item(_ id: String) -> LibraryItem? { items.first { $0.id == id } }

    /// Forgets the recent searches and lists. No photo is touched.
    func clearRecents() {
        dismissedIDs.formUnion(recentlyEdited.map(\.id))
        (recentSearches, viewedIDs, editedIDs) = ([], [], [])
        for key in ["searches", "viewed", "edited"] { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set(Array(dismissedIDs), forKey: "editedDismissed")
    }

    func viewed(_ id: String) {
        viewedIDs = Array(([id] + viewedIDs.filter { $0 != id }).prefix(60))
        UserDefaults.standard.set(viewedIDs, forKey: "viewed")
    }

    private func list(_ ids: [String]) -> [LibraryItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Newest first.
    var recentlyViewed: [LibraryItem] { list(viewedIDs) }

    /// What was edited here comes first, then whatever else carries edits.
    var recentlyEdited: [LibraryItem] {
        let here = list(editedIDs)
        let known = Set(here.map(\.id))
        return here + items.reversed().filter { $0.isEdited && !known.contains($0.id) && !dismissedIDs.contains($0.id) }.prefix(60)
    }

    func deviceMembers(ofAlbum id: String) -> Set<String> {
        var ids = Set<String>()
        for album in [id] {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil)
                .enumerateObjects { collection, _, _ in
                    PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { asset, _, _ in
                        ids.insert(asset.localIdentifier)
                    }
                }
        }
        return ids
    }

    private func isOutsideAlbums(_ item: LibraryItem) -> Bool {
        item.isOnDevice
            ? !inDeviceAlbums.contains(item.id) && item.twin.map(serverNotInAlbum.contains) != false
            : serverNotInAlbum.contains(item.id)
    }

    /// Collects which photos are in albums, which isn't part of the photo list itself.
    func prepare() async {
        isFiltering = true
        defer { isFiltering = false; refresh() }
        inDeviceAlbums = []
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        albums.enumerateObjects { album, _, _ in
            PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                self.inDeviceAlbums.insert(asset.localIdentifier)
            }
        }
        do {
            var ids = Set<String>()
            var cursor: String?
            repeat {
                let page = try await client.assets(cursor: cursor, notInAlbum: true)
                ids.formUnion(page.items.map(\.id))
                cursor = page.next
            } while cursor != nil
            serverNotInAlbum = ids
        } catch {
            serverError = error.localizedDescription
        }
    }

    /// A server photo is treated as a copy of a device photo when both the file
    /// name (without extension) and the capture second match.
    private nonisolated static func merged(device: [PHAsset], server: [ImmichAsset]) async -> [LibraryItem] {
        var bySecond: [Int: [(index: Int, name: String)]] = [:]
        let parser = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let dates = server.map { (try? parser.parse($0.fileCreatedAt)) ?? .distantPast }
        for (index, asset) in server.enumerated() {
            bySecond[Int(dates[index].timeIntervalSince1970), default: []]
                .append((index, stem(asset.originalFileName)))
        }

        let cities = Dictionary(server.compactMap { asset in asset.exifInfo?.city.map { (asset.id, $0) } },
                                uniquingKeysWith: { first, _ in first })
        let exif = Dictionary(server.compactMap { asset in asset.exifInfo.map { (asset.id, $0) } },
                              uniquingKeysWith: { first, _ in first })
        // Favorited in either place counts.
        let liked = Set(server.filter { $0.isFavorite == true }.map(\.id))
        var duplicates = Set<Int>()
        var result: [LibraryItem] = []
        for asset in device {
            let date = asset.creationDate ?? .distantPast
            let second = Int(date.timeIntervalSince1970)
            var twin: String?
            // Looking up a file name is slow, so only do it when the time matches.
            if let candidates = bySecond[second],
               let name = PHAssetResource.assetResources(for: asset).first?.originalFilename,
               let match = candidates.first(where: { $0.name == stem(name) && !duplicates.contains($0.index) }) {
                duplicates.insert(match.index)
                twin = server[match.index].id
            }
            let place = asset.location?.coordinate
            result.append(LibraryItem(
                id: asset.localIdentifier, date: date, added: asset.addedDate ?? date, source: .device(asset),
                isVideo: asset.mediaType == .video, seconds: Int(asset.duration),
                isFavorite: asset.isFavorite || twin.map(liked.contains) == true, isEdited: asset.hasAdjustments,
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                isScreenRecording: asset.mediaSubtypes.contains(.videoScreenRecording),
                aspect: CGFloat(max(asset.pixelWidth, 1)) / CGFloat(max(asset.pixelHeight, 1)), twin: twin,
                latitude: place?.latitude ?? twin.flatMap { exif[$0]?.latitude },
                longitude: place?.longitude ?? twin.flatMap { exif[$0]?.longitude },
                city: twin == nil ? nil : cities[twin!]))
        }
        for (index, asset) in server.enumerated() where !duplicates.contains(index) {
            let camera = asset.exifInfo?.make?.isEmpty == false
            let name = asset.originalFileName.lowercased()
            result.append(LibraryItem(
                id: asset.id, date: dates[index],
                added: asset.createdAt.flatMap { try? parser.parse($0) } ?? dates[index],
                source: .server(asset.id),
                isVideo: asset.type == "VIDEO", seconds: (asset.duration ?? 0) / 1000,
                isFavorite: asset.isFavorite ?? false, isEdited: asset.isEdited ?? false,
                // Immich has no screenshot flag, so go by the file.
                isScreenshot: name.contains("screenshot") || (name.hasSuffix(".png") && !camera),
                isScreenRecording: asset.type == "VIDEO" && (name.hasPrefix("screenrecording") || name.hasPrefix("screen recording") || name.hasPrefix("rpreplay")),
                aspect: CGFloat(max(asset.width ?? 1, 1)) / CGFloat(max(asset.height ?? 1, 1)),
                fileName: asset.originalFileName,
                latitude: asset.exifInfo?.latitude, longitude: asset.exifInfo?.longitude, city: asset.exifInfo?.city))
        }
        return result.sorted { $0.date < $1.date }
    }

    /// An Immich album's photos. Those outside your own timeline, such as other people's
    /// in a shared album or archived ones, come back as "extra".
    func albumItems(_ album: String) async throws -> (own: Set<String>, extra: [LibraryItem]) {
        var assets: [ImmichAsset] = []
        var cursor: String?
        repeat {
            let page = try await client.assets(cursor: cursor, album: album)
            assets += page.items.filter { !$0.isTrashed && ($0.visibility == "timeline" || $0.visibility == "archive") }
            cursor = page.next
        } while cursor != nil
        let wanted = Set(assets.map(\.id))
        let own = items.filter { $0.immichID.map(wanted.contains) == true }
        let have = Set(own.compactMap(\.immichID))
        let extra = await Self.merged(device: [], server: assets.filter { !have.contains($0.id) })
        return (Set(own.map(\.id)), extra)
    }

    private nonisolated static func stem(_ name: String) -> String {
        (name as NSString).deletingPathExtension.lowercased()
    }
}
