import Photos
import SwiftUI

/// A set of photos that a card or row on the Collections page opens.
enum CollectionPlace: Hashable {
    case day(Date), savedToday, favorites, recentlySaved, videos, screenshots, screenRecordings
    case recentlyViewed, recentlyEdited, featured, hidden, deleted
    case group(SearchCollection)
    case trip(city: String)
    case allAlbums, sharedAlbums, allDays, allPeople

    var title: String {
        switch self {
        case .day(let day): day.formatted(.dateTime.day().month(.abbreviated).year())
        case .savedToday: "Saved Today"
        case .favorites: "Favorites"
        case .recentlySaved: "Recently Saved"
        case .videos: "Videos"
        case .screenshots: "Screenshots"
        case .screenRecordings: "Screen Recordings"
        case .recentlyViewed: "Recently Viewed"
        case .recentlyEdited: "Recently Edited"
        case .featured: "Featured Photos"
        case .hidden: "Hidden"
        case .deleted: "Recently Deleted"
        case .group(let collection): collection.name
        case .trip(let city): city
        case .allAlbums: "Albums"
        case .sharedAlbums: "Shared Albums"
        case .allDays: "Recent Days"
        case .allPeople: "People"
        }
    }
}

/// The sections of the page, in the order they come before anyone reorders them.
enum CollectionSection: String, CaseIterable, Identifiable {
    case albums = "Albums", days = "Recent Days", people = "People & Pets", pinned = "Pinned"
    case memories = "Memories", trips = "Trips", featured = "Featured Photos", media = "Media Types"
    case utilities = "Utilities", shared = "Shared Albums"

    var id: String { rawValue }
}

enum PinnedItem: String, CaseIterable, Identifiable {
    case favorites = "Favorites", saved = "Recently Saved", videos = "Videos", screenshots = "Screenshots"
    var id: String { rawValue }

    var place: CollectionPlace {
        switch self {
        case .favorites: .favorites
        case .saved: .recentlySaved
        case .videos: .videos
        case .screenshots: .screenshots
        }
    }
}

/// What the page shows that isn't part of the photo list.
struct CollectionsData {
    struct Card: Identifiable {
        let collection: SearchCollection
        var cover: String?
        var shared = false
        var id: String { collection.id }
    }
    var albums: [Card] = []
    var people: [ImmichPerson] = []
    var peopleProblem = false
    var avatar: UIImage?

    @MainActor mutating func load(store: LibraryStore) async {
        let client = store.client
        var cards: [Card] = []
        let device = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        device.enumerateObjects { album, _, _ in
            let last = PHAsset.fetchAssets(in: album, options: nil).lastObject
            cards.append(Card(collection: SearchCollection(
                kind: .album, name: album.localizedTitle ?? "Album", key: album.localIdentifier, onDevice: true),
                cover: last?.localIdentifier))
        }
        for album in (try? await client.albums()) ?? [] {
            cards.append(Card(collection: SearchCollection(kind: .album, name: album.albumName, key: album.id),
                              cover: album.albumThumbnailAssetId, shared: album.shared == true))
        }
        albums = cards
        do {
            // Named people first.
            people = try await client.people().sorted { !$0.name.isEmpty && $1.name.isEmpty }
            peopleProblem = false
        } catch {
            peopleProblem = true
        }
        if avatar == nil, let picture = try? await client.profilePicture() { avatar = UIImage(data: picture) }
    }
}
