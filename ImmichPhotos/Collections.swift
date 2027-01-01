import Photos
import SwiftUI

/// A set of photos that a card or row on the Collections page opens.
enum CollectionPlace: Hashable {
    case day(Date), savedToday, favorites, recentlySaved, videos, screenshots, screenRecordings
    case recentlyViewed, recentlyEdited, featured, hidden, deleted
    case group(SearchCollection)
    case personGroup(PeopleGroup)
    case map
    /// The photos of one pin on the map.
    case spot(ids: [String])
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
        case .personGroup(let group): group.name
        case .map: "Map"
        case .spot(let ids): "\(ids.count.formatted()) Photo\(ids.count == 1 ? "" : "s")"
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
    case memories = "Memories", trips = "Trips", map = "Map", featured = "Featured Photos", media = "Media Types"
    case utilities = "Utilities", shared = "Shared Albums"

    var id: String { rawValue }
}

/// What can be pinned besides albums. The raw values are what is stored.
enum PinnedItem: String, CaseIterable, Identifiable {
    case favorites = "Favorites", saved = "Recently Saved", videos = "Videos", screenshots = "Screenshots"
    case recordings = "Screen Recordings", viewed = "Recently Viewed", edited = "Recently Edited"
    case hidden = "Hidden", deleted = "Recently Deleted"
    var id: String { rawValue }

    var place: CollectionPlace {
        switch self {
        case .favorites: .favorites
        case .saved: .recentlySaved
        case .videos: .videos
        case .screenshots: .screenshots
        case .recordings: .screenRecordings
        case .viewed: .recentlyViewed
        case .edited: .recentlyEdited
        case .hidden: .hidden
        case .deleted: .deleted
        }
    }

    var symbol: String {
        switch self {
        case .favorites: "heart.fill"
        case .saved: "square.and.arrow.down"
        case .videos: "video.fill"
        case .screenshots: "camera.viewfinder"
        case .recordings: "record.circle"
        case .viewed: "eye.fill"
        case .edited: "slider.horizontal.3"
        case .hidden: "eye.slash.fill"
        case .deleted: "trash.fill"
        }
    }

    var locked: Bool { self == .hidden || self == .deleted }
}

/// The pinned list is kept as comma-separated keys: a PinnedItem, or "album:" and its id.
enum Pins {
    static let standard = "Favorites,Recently Saved,Videos"

    static func list(_ stored: String) -> [String] { stored.split(separator: ",").map(String.init) }

    static func key(album: SearchCollection) -> String { "album:\(album.key)" }

    static func toggled(_ key: String, in stored: String) -> String {
        var keys = list(stored)
        if let at = keys.firstIndex(of: key) { keys.remove(at: at) } else { keys.append(key) }
        return keys.joined(separator: ",")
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
    var albumsProblem: String?
    var people: [ImmichPerson] = []
    var peopleProblem = false
    var avatar: UIImage?

    @MainActor mutating func load(store: LibraryStore) async {
        let client = store.client
        var cards: [Card] = []
        do {
            for album in try await client.albums() {
                cards.append(Card(collection: SearchCollection(kind: .album, name: album.albumName, key: album.id),
                                  cover: album.albumThumbnailAssetId, shared: album.shared == true))
            }
            albumsProblem = nil
        } catch {
            albumsProblem = error.localizedDescription
        }
        let device = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        device.enumerateObjects { album, _, _ in
            guard let last = PHAsset.fetchAssets(in: album, options: nil).lastObject else { return }
            cards.append(Card(collection: SearchCollection(
                kind: .album, name: album.localizedTitle ?? "Album", key: album.localIdentifier, onDevice: true),
                cover: last.localIdentifier))
        }
        albums = cards
        do {
            // Favorites first, then those with a name.
            let found = try await client.people()
            let rank = { (person: ImmichPerson) in person.isFavorite == true ? 0 : person.name.isEmpty ? 2 : 1 }
            people = found.enumerated()
                .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
                .map(\.element)
            peopleProblem = false
        } catch {
            peopleProblem = true
        }
        if avatar == nil, let picture = try? await client.profilePicture() { avatar = UIImage(data: picture) }
    }
}
