import SwiftUI

/// A square card with its name in the corner.
struct CollectionTile<Picture: View>: View {
    let title: String
    let side: CGFloat
    @ViewBuilder var picture: Picture

    var body: some View {
        Color(.secondarySystemBackground)
            .frame(width: side, height: side)
            .overlay { picture.frame(width: side, height: side).allowsHitTesting(false) }
            .clipped()
            .overlay {
                if !title.isEmpty {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(side > 200 ? .body.weight(.semibold) : .footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(side > 200 ? 16 : 10)
            }
            .clipShape(.rect(cornerRadius: side > 150 ? 22 : 16))
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }
}

struct AlbumTile: View {
    let card: CollectionsData.Card
    let item: LibraryItem?
    let client: ImmichClient
    let side: CGFloat

    var body: some View {
        CollectionTile(title: card.collection.name, side: side) {
            if let item {
                Thumbnail(item: item, client: client, pixels: 700)
            } else if !card.collection.onDevice, let cover = card.cover {
                // The cover isn't among the loaded photos, as in someone else's shared album.
                ServerCover(id: cover, client: client)
            } else {
                Image(systemName: "photo.on.rectangle").font(.title).foregroundStyle(.tertiary)
            }
        }
    }
}

/// The latest few pictures of a set, tiled.
struct Collage: View {
    let items: [LibraryItem]
    let client: ImmichClient

    var body: some View {
        let across = items.count >= 9 ? 3 : items.count >= 4 ? 2 : 1
        let shown = Array(items.suffix(across * across).reversed())
        VStack(spacing: 1) {
            ForEach(0..<across, id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(0..<across, id: \.self) { column in
                        let index = row * across + column
                        Color.clear
                            .overlay {
                                if index < shown.count {
                                    Thumbnail(item: shown[index], client: client, pixels: 200)
                                }
                            }
                            .clipped()
                    }
                }
            }
        }
    }
}

struct Face: View {
    let person: String
    let client: ImmichClient
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.fill").font(.title).foregroundStyle(.tertiary)
            }
        }
        .task(id: person) {
            if let data = try? await client.face(of: person) { image = UIImage(data: data) }
        }
    }
}

enum RecentDays {
    /// The latest days with photos, newest first, each with a picture for its card.
    static func list(_ items: [LibraryItem], limit: Int) -> [(day: Date, cover: LibraryItem)] {
        var days: [(day: Date, cover: LibraryItem)] = []
        for item in items.reversed() {
            let day = Calendar.current.startOfDay(for: item.date)
            if days.last?.day != day {
                if days.count == limit { break }
                days.append((day, item))
            } else if days.last!.cover.isScreenshot && !item.isScreenshot {
                days[days.count - 1].cover = item
            }
        }
        return days
    }
}

/// One set of photos, in the library's grid.
struct CollectionPage: View {
    let store: LibraryStore
    let client: ImmichClient
    let place: CollectionPlace

    @Environment(\.dismiss) private var dismiss
    @State private var filters = ResultFilters()
    @State private var members: Set<String>?
    @State private var putAway: [LibraryItem]?
    @State private var problem: String?
    @State private var opened: Opened?
    /// Where each thumbnail of the put-away grid is, for the viewer to fly from and back to.
    @State private var frames = Frames()
    @State private var lifted: String?

    private struct Opened: Identifiable { let id: String }
    private final class Frames { var byID: [String: CGRect] = [:] }

    static func items(for place: CollectionPlace, in all: [LibraryItem], store: LibraryStore) -> [LibraryItem] {
        let calendar = Calendar.current
        switch place {
        case .day(let day): return all.filter { calendar.isDate($0.date, inSameDayAs: day) }
        case .savedToday: return all.filter { calendar.isDateInToday($0.added) }
        case .favorites: return all.filter(\.isFavorite)
        case .recentlySaved: return Array(all.sorted { $0.added < $1.added }.suffix(200))
        case .videos: return all.filter(\.isVideo)
        case .screenshots: return all.filter(\.isScreenshot)
        case .screenRecordings: return all.filter(\.isScreenRecording)
        case .recentlyViewed: return store.recentlyViewed
        case .recentlyEdited: return store.recentlyEdited
        case .featured:
            let left = store.notFeatured
            return all.filter {
                $0.isFavorite && !$0.isVideo && !$0.isScreenshot
                    && !left.contains($0.id) && $0.immichID.map(left.contains) != true
            }
        case .trip(let city): return all.filter { $0.city == city }
        default: return []
        }
    }

    private var isPutAway: Bool { place == .hidden || place == .deleted }

    private func shown() -> [LibraryItem] {
        let list: [LibraryItem] = if isPutAway {
            putAway ?? []
        } else if case .group = place {
            store.items.filter { members?.contains($0.id) == true }
        } else {
            Self.items(for: place, in: store.items, store: store)
        }
        return filters.apply(to: list, in: store)
    }

    private var loading: Bool {
        if isPutAway { return putAway == nil && problem == nil }
        if case .group = place { return members == nil }
        return false
    }

    var body: some View {
        Group {
            if loading {
                ProgressView()
            } else if let problem {
                ContentUnavailableView("Couldn't Load", systemImage: "exclamationmark.icloud",
                                       description: Text(problem))
            } else if shown().isEmpty {
                ContentUnavailableView(place.title, systemImage: "photo.on.rectangle",
                                       description: Text(emptyText))
            } else if isPutAway {
                // Only to look at: the library's actions don't apply to photos that are put away.
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                        ForEach(shown()) { item in
                            Button { instantly { opened = Opened(id: item.id) } } label: {
                                Thumbnail(item: item, client: client, pixels: 400)
                            }
                            .buttonStyle(.plain)
                            .opacity(lifted == item.id ? 0 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.byID[item.id] = $0 }
                            .onDisappear { frames.byID[item.id] = nil }
                        }
                    }
                }
            } else {
                LibraryView(store: store, client: client, results: GridResults(
                    key: "\(place.title)-\(filters)", items: shown, columns: filters.columns,
                    setColumns: { filters.columns = $0 },
                    header: { selecting, selected in
                        AnyView(ResultsTitle(title: place.title, store: store, filters: $filters, selecting: selecting,
                                             selected: selected, items: shown, hasResults: true, back: { dismiss() })
                            .padding(.horizontal)
                            .padding(.bottom, 6))
                    }))
            }
        }
        .safeAreaBar(edge: .top) {
            // The grid brings its own title; the other states need one.
            if loading || problem != nil || isPutAway || shown().isEmpty {
                PageTitle(title: place.title, back: { dismiss() })
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background(SwipeBack())
        .fullScreenCover(item: $opened) { first in
            PhotoViewer(store: store, client: client, start: first.id, source: shown, readOnly: true) { id in
                lifted = id
            } onClose: {
                instantly { opened = nil }
            } cellFrame: {
                frames.byID[$0]
            } onLanded: {
                lifted = nil
            }
        }
        .task {
            if case .group(let collection) = place {
                members = await SearchModel.members(of: collection, store: store)
            }
            if isPutAway {
                do { putAway = try await store.putAway(trashed: place == .deleted) }
                catch { problem = error.localizedDescription }
            }
        }
    }

    private var emptyText: String {
        switch place {
        case .hidden: "Photos in Immich's archive appear here. iOS doesn't let apps show the iPhone's hidden photos."
        case .deleted: "Photos in Immich's trash appear here. iOS doesn't let apps show the iPhone's deleted photos."
        default: "Nothing here yet."
        }
    }
}

struct PageTitle: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack {
            Button(action: back) { Image(systemName: "chevron.backward").frame(width: 30, height: 30) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Back")
            Text(title).font(.title2.bold()).lineLimit(1)
            Spacer()
        }
        .frame(minHeight: 44)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }
}

/// A page of cards, two across.
private struct CardGrid<Content: View>: View {
    let title: String
    @ViewBuilder var content: (CGFloat) -> Content

    @Environment(\.dismiss) private var dismiss
    @State private var side: CGFloat = 180

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                content(side)
            }
            .padding(.horizontal)
        }
        .onGeometryChange(for: CGFloat.self) { ($0.size.width - 40) / 2 } action: { side = max($0, 1) }
        .safeAreaBar(edge: .top) { PageTitle(title: title, back: { dismiss() }) }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background(SwipeBack())
    }
}

struct AlbumGrid: View {
    let store: LibraryStore
    let client: ImmichClient
    @Binding var data: CollectionsData
    let sharedOnly: Bool
    let open: (CollectionPlace) -> Void

    var body: some View {
        CardGrid(title: sharedOnly ? "Shared Albums" : "Albums") { side in
            ForEach(data.albums.filter { !sharedOnly || $0.shared }) { album in
                NavigationLink(value: CollectionPlace.group(album.collection)) {
                    AlbumTile(card: album,
                              item: album.cover.flatMap { id in store.items.last { $0.id == id || $0.twin == id } },
                              client: client, side: side)
                }
                .buttonStyle(.plain)
                .modifier(AlbumMenu(store: store, card: album,
                                    cover: album.cover.flatMap { id in store.items.last { $0.id == id || $0.twin == id } },
                                    open: { open(.group(album.collection)) }) {
                    var fresh = data
                    await fresh.load(store: store)
                    data = fresh
                })
            }
        }
    }
}

struct PeopleGrid: View {
    let client: ImmichClient
    let people: [ImmichPerson]

    var body: some View {
        CardGrid(title: "People") { side in
            ForEach(people) { person in
                NavigationLink(value: CollectionPlace.group(
                    SearchCollection(kind: .person, name: person.name.isEmpty ? "Unnamed" : person.name, key: person.id))) {
                    CollectionTile(title: person.name, side: side) { Face(person: person.id, client: client) }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct DayGrid: View {
    let store: LibraryStore
    let client: ImmichClient

    var body: some View {
        CardGrid(title: "Recent Days") { side in
            ForEach(RecentDays.list(store.items, limit: 40), id: \.day) { day in
                NavigationLink(value: CollectionPlace.day(day.day)) {
                    CollectionTile(title: CollectionPlace.day(day.day).title, side: side) {
                        Thumbnail(item: day.cover, client: client, pixels: 600)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
