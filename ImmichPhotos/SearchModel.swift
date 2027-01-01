import Foundation
import Observation

/// Something a search can turn up besides single photos.
struct SearchCollection: Identifiable, Hashable {
    enum Kind: String { case person = "Person", album = "Album", keyword = "Keyword", place = "Place" }
    let kind: Kind
    let name: String
    /// The Immich or iPhone album, person or keyword behind it.
    let key: String
    var onDevice = false
    var id: String { "\(kind.rawValue)-\(key)" }

    var symbol: String {
        switch kind {
        case .person: "person.crop.circle"
        case .album: "rectangle.stack"
        case .keyword: "tag"
        case .place: "mappin.and.ellipse"
        }
    }
}

/// What the words in the search field find.
@MainActor @Observable
final class SearchModel {
    private(set) var searching = false
    /// The words the results below belong to.
    private(set) var answered = ""
    private(set) var matches = Set<String>()
    private(set) var collections: [SearchCollection] = []
    private(set) var problem: String?

    private var people: [ImmichPerson]?
    private var keywords: [ImmichTag]?

    func clear() {
        (searching, answered, matches, collections, problem) = (false, "", [], [], nil)
    }

    /// Call from a task keyed on the text, so that typing on cancels what was under way.
    func search(_ text: String, store: LibraryStore) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return clear() }
        guard query != answered else { return }
        searching = true
        // Wait for a pause in the typing.
        guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        let client = store.client

        // What can be told without asking: the date, the place and the kind.
        var found = Set(store.items.filter { Self.describes($0, query) }.map(\.id))
        var server = Set<String>()
        var failure: String?

        if people == nil { people = try? await client.people() }
        if keywords == nil { keywords = try? await client.allKeywords() }
        let named = (people ?? []).filter { !$0.name.isEmpty && $0.name.localizedStandardContains(query) }
        let tagged = (keywords ?? []).filter { $0.value.localizedStandardContains(query) }

        // Immich looks at the picture itself, and separately at its name, caption and any text in it.
        do { server.formUnion(try await client.search("smart", ["query": query, "size": 100])) }
        catch { failure = error.localizedDescription }
        for field in ["originalFileName", "description", "ocr"] {
            server.formUnion((try? await client.search("metadata", [field: query, "size": 500])) ?? [])
        }
        for person in named {
            server.formUnion((try? await client.search("metadata", ["personIds": [person.id], "size": 1000])) ?? [])
        }
        for tag in tagged {
            server.formUnion((try? await client.search("metadata", ["tagIds": [tag.id], "size": 1000])) ?? [])
        }
        guard !Task.isCancelled else { return }

        found.formUnion(store.items.filter { $0.immichID.map(server.contains) == true }.map(\.id))

        var sets = named.map { SearchCollection(kind: .person, name: $0.name, key: $0.id) }
        sets += store.serverAlbums.filter { $0.name.localizedStandardContains(query) }
            .map { SearchCollection(kind: .album, name: $0.name, key: $0.id) }
        sets += store.deviceAlbums.filter { $0.name.localizedStandardContains(query) }
            .map { SearchCollection(kind: .album, name: $0.name, key: $0.id, onDevice: true) }
        sets += tagged.map { SearchCollection(kind: .keyword, name: $0.value, key: $0.id) }
        sets += Set(store.items.compactMap(\.city)).filter { $0.localizedStandardContains(query) }.sorted()
            .map { SearchCollection(kind: .place, name: $0, key: $0) }

        matches = found
        collections = sets
        problem = failure
        answered = query
        searching = false
    }

    /// Whether every word fits the photo's date, place or kind, e.g. "video october 2026".
    private static func describes(_ item: LibraryItem, _ query: String) -> Bool {
        var words = [item.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())]
        if let city = item.city { words.append(city) }
        if item.isVideo { words.append("video videos") }
        if item.isScreenshot { words.append("screenshot screenshots") }
        if item.isFavorite { words.append("favorite favorites") }
        let text = words.joined(separator: " ")
        let asked = query.split(separator: " ")
        return asked.allSatisfy { $0.count >= 3 && text.localizedStandardContains($0) }
    }

    /// The photos of one collection.
    static func members(of collection: SearchCollection, store: LibraryStore) async -> Set<String> {
        let client = store.client
        var server: [String] = []
        switch collection.kind {
        case .place:
            return Set(store.items.filter { $0.city == collection.key }.map(\.id))
        case .album where collection.onDevice:
            return store.deviceMembers(ofAlbum: collection.key)
        case .album:
            server = (try? await client.search("metadata", ["albumIds": [collection.key], "size": 1000])) ?? []
        case .person:
            server = (try? await client.search("metadata", ["personIds": [collection.key], "size": 1000])) ?? []
        case .keyword:
            server = (try? await client.search("metadata", ["tagIds": [collection.key], "size": 1000])) ?? []
        }
        let wanted = Set(server)
        return Set(store.items.filter { $0.immichID.map(wanted.contains) == true }.map(\.id))
    }
}
