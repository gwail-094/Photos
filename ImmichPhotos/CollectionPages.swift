import SwiftUI

/// A square card with its name in the corner.
struct CollectionTile<Picture: View>: View {
    let title: String
    let side: CGFloat
    @ViewBuilder var picture: Picture
    @Environment(\.lifted) private var lifted

    var body: some View {
        let corner: CGFloat = lifted ? 0 : side > 150 ? 22 : 16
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
            .clipShape(.rect(cornerRadius: corner))
            .contentShape(.rect)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: corner))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }
}

extension EnvironmentValues {
    /// The card held up by a long press. The system rounds it, and a second rounding underneath
    /// would show white in the corners.
    @Entry var lifted = false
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
        .task(id: "\(person) \(FaceChanges.shared.count)") {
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
    @State private var putAwayLoaded = false
    @State private var problem: String?
    /// Photos about to be deleted for good, once that has been confirmed.
    @State private var purging: [LibraryItem] = []
    @State private var confirmPurge = false
    /// Leaves select mode once they are gone.
    @State private var purged: () -> Void = {}
    @State private var failure: String?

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
        case .spot(let ids):
            let wanted = Set(ids)
            return all.filter { wanted.contains($0.id) }
        default: return []
        }
    }

    private var isPutAway: Bool { place == .hidden || place == .deleted }

    /// Whether Immich has to be asked which photos belong here.
    private var isSearched: Bool {
        switch place {
        case .group, .personGroup: true
        default: false
        }
    }

    private func shown() -> [LibraryItem] {
        let list: [LibraryItem] = if isPutAway {
            place == .deleted ? store.trashed : store.archived
        } else if isSearched {
            store.items.filter { members?.contains($0.id) == true }
        } else {
            Self.items(for: place, in: store.items, store: store)
        }
        return filters.apply(to: list, in: store)
    }

    private var loading: Bool {
        if isPutAway { return !putAwayLoaded && problem == nil }
        if isSearched { return members == nil }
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
            } else {
                let deleted = place == .deleted
                LibraryView(store: store, client: client, results: GridResults(
                    key: "\(place.title)-\(filters)", items: shown, columns: filters.columns,
                    setColumns: { filters.columns = $0 },
                    header: { selecting, selected in
                        AnyView(ResultsTitle(title: place.title, store: store, filters: $filters, selecting: selecting,
                                             selected: selected, items: shown, hasResults: true, back: { dismiss() },
                                             subtitle: deleted ? count(shown().count) : nil,
                                             actions: deleted ? { AnyView(deletedMenu(selecting: selecting,
                                                                                      selected: selected)) } : nil)
                            .padding(.horizontal)
                            .padding(.bottom, 6))
                    },
                    selectionBar: deleted ? { _, selected in
                        let picked = shown().filter { selected.wrappedValue.contains($0.id) }
                        return AnyView(ShowSelectedButton(client: client, items: picked, selected: selected,
                                                          title: "\(count(picked.count)) Selected"))
                    } : nil,
                    unfavorites: place == .favorites))
            }
        }
        .safeAreaBar(edge: .top) {
            // The grid brings its own title; the other states need one.
            if loading || problem != nil || shown().isEmpty {
                PageTitle(title: place.title, back: { dismiss() })
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background(SwipeBack())
        .alert("\(purging.count == 1 ? "This item" : "These \(purging.count) items") will be permanently deleted from Immich. This can't be undone.",
                            isPresented: $confirmPurge) {
            Button("Cancel", role: .cancel) {}
            Button("Delete \(count(purging.count))", role: .destructive) {
                let many = purging
                act {
                    try await store.deleteForGood(many)
                    purged()
                }
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        } message: {
            Text(failure ?? "")
        }
        .task {
            if case .group(let collection) = place {
                members = await SearchModel.members(of: collection, store: store)
            }
            if case .personGroup(let group) = place { members = await group.photos(in: store) }
            if isPutAway {
                do {
                    try await store.loadPutAway(trashed: place == .deleted)
                    putAwayLoaded = true
                } catch { problem = error.localizedDescription }
            }
        }
    }

    private func count(_ number: Int) -> String { "\(number) Item\(number == 1 ? "" : "s")" }

    /// Delete or recover the selected photos, or all of them when none are.
    private func deletedMenu(selecting: Binding<Bool>, selected: Binding<Set<String>>) -> some View {
        let picked = shown().filter { selected.wrappedValue.contains($0.id) }
        let all = picked.isEmpty
        let done = {
            selecting.wrappedValue = false
            selected.wrappedValue = []
        }
        return Menu {
            Button(all ? "Delete All" : "Delete", systemImage: "trash", role: .destructive) {
                purging = all ? shown() : picked
                purged = done
                confirmPurge = true
            }
            Button(all ? "Recover All" : "Recover", systemImage: "arrow.uturn.backward") {
                let many = all ? shown() : picked
                act {
                    try await store.recover(many)
                    done()
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.primary)
        .accessibilityLabel("Actions")
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { failure = error.localizedDescription }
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
        .fadingTopBar { PageTitle(title: title, back: { dismiss() }) }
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
