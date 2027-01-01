import LocalAuthentication
import SwiftUI

struct CollectionsView: View {
    let store: LibraryStore
    let client: ImmichClient

    @AppStorage("collectionOrder") private var storedOrder = ""
    @AppStorage("collectionsCollapsed") private var storedCollapsed = ""
    @AppStorage("collectionPinned") private var storedPinned = Pins.standard
    /// 0 is one large card at a time, 1 small tiles, 2 medium ones.
    @AppStorage("collectionSize") private var size = 0

    @State private var data = CollectionsData()
    @State private var path: [CollectionPlace] = []
    @State private var reordering = false
    @State private var showingAccount = false
    @AppStorage(Preference.featured) private var featured = true
    @State private var editingPins = false
    @State private var width: CGFloat = 400
    @State private var scrolled = false
    // Set by the featured photos' long-press menu.
    @State private var exporter = Exporter()
    @State private var hiding: LibraryItem?
    @State private var trashing: LibraryItem?
    @State private var albumFor: LibraryItem?
    @State private var albumName = ""
    @State private var actionError: String?
    @State private var opened: Opened?
    private struct Opened: Identifiable { let id: String }

    private var order: [CollectionSection] {
        let saved = storedOrder.split(separator: ",").compactMap { CollectionSection(rawValue: String($0)) }
        return saved + CollectionSection.allCases.filter { !saved.contains($0) }
    }
    private var collapsed: Set<String> { Set(storedCollapsed.split(separator: ",").map(String.init)) }
    private var pinned: [String] { Pins.list(storedPinned) }

    /// The width of one square tile.
    private var tile: CGFloat { size == 2 ? (width - 40) / 2 : (width - 48) / 3.15 }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if reordering { reorderList } else { page }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 100) }
            .safeAreaBar(edge: .top) {
                // A soft shade so the title stays readable over what scrolls under it.
                header.background {
                    LinearGradient(colors: [Color(.systemBackground).opacity(0.9),
                                            Color(.systemBackground).opacity(0.7), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -24)
                        .ignoresSafeArea()
                        .opacity(scrolled ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .navigationBar)
            .toolbarVisibility(reordering ? .hidden : .automatic, for: .tabBar)
            .navigationDestination(for: CollectionPlace.self) { place in
                switch place {
                case .allAlbums: AlbumGrid(store: store, client: client, data: $data, sharedOnly: false) { path.append($0) }
                case .sharedAlbums: AlbumGrid(store: store, client: client, data: $data, sharedOnly: true) { path.append($0) }
                case .allPeople: PeoplePage(store: store, client: client, data: $data) { path.append($0) }
                case .map: MapPage(store: store, client: client) { path.append($0) }
                case .allDays: DayGrid(store: store, client: client)
                case .group(let album) where album.kind == .album:
                    AlbumPage(store: store, client: client, album: album) { Task { await reload() } }
                default: CollectionPage(store: store, client: client, place: place)
                }
            }
        }
        // Again once the photos are in, as the covers come from among them.
        .task(id: store.isLoading) { await reload() }
        // A name or a face was changed from the viewer.
        .onChange(of: FaceChanges.shared.count) { Task { await reload() } }
        .sheet(isPresented: $editingPins) { pinEditor }
        .fullScreenCover(item: $opened) { first in
            PhotoViewer(store: store, client: client, start: first.id,
                        source: { CollectionPage.items(for: .featured, in: store.items, store: store) }) { _ in
            } onClose: {
                instantly { opened = nil }
            }
        }
        .sharing(exporter)
        .sheet(isPresented: $showingAccount) {
            AccountSheet(store: store, avatar: data.avatar) {
                await store.loadServer()
                await reload()
            }
        }
        .confirmationDialog("This photo is only on Immich.", isPresented: present($hiding),
                            titleVisibility: .visible, presenting: hiding) { item in
            Button("Move to Immich Archive", role: .destructive) { act { try await store.hide(item) } }
        }
        .confirmationDialog("This photo will be moved to the Immich Trash.", isPresented: present($trashing),
                            titleVisibility: .visible, presenting: trashing) { item in
            Button("Delete Photo", role: .destructive) { act { try await store.delete(item) } }
        }
        .alert("New Album", isPresented: present($albumFor), presenting: albumFor) { item in
            TextField("Name", text: $albumName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = albumName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    act {
                        try await store.createAlbum(named: name, with: item)
                        await reload()
                    }
                }
            }
        }
        .alert("Something went wrong", isPresented: present($actionError)) {
        } message: {
            Text(actionError ?? "")
        }
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch {
                // Tapping "Don't Allow" on the system sheet isn't a failure.
                if (error as NSError).code != 3072 { actionError = error.localizedDescription }
            }
        }
    }

    private func reload() async {
        var fresh = data
        await fresh.load(store: store)
        data = fresh
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Collections").font(.largeTitle.bold())
            Spacer()
            if reordering {
                Button { reordering = false } label: {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Done")
            } else {
                Menu {
                    Picker("Size", selection: $size) {
                        Label("Large", systemImage: "rectangle.grid.1x2.fill").tag(0)
                        Label("Small", systemImage: "square.grid.3x3.fill").tag(1)
                        Label("Medium", systemImage: "square.grid.2x2.fill").tag(2)
                    }
                    .pickerStyle(.palette)
                    Button("Show All") { withAnimation(Self.folding) { storedCollapsed = "" } }
                    Button("Collapse All") {
                        withAnimation(Self.folding) {
                            storedCollapsed = CollectionSection.allCases.map(\.rawValue).joined(separator: ",")
                        }
                    }
                    Divider()
                    Button("Reorder") { reordering = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("More")

                Button { showingAccount = true } label: {
                    Group {
                        if let avatar = data.avatar {
                            Image(uiImage: avatar).resizable().scaledToFill()
                        } else {
                            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Account")
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 4)
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let items = store.items
                ForEach(order.filter { featured || ($0 != .featured && $0 != .memories) }) { section in
                    let closed = collapsed.contains(section.rawValue)
                    VStack(alignment: .leading, spacing: 0) {
                        title(of: section)
                        Collapsible(closed: closed) {
                            content(of: section, items: items).padding(.top, 8)
                        }
                        Divider()
                            .padding(.horizontal)
                            .padding(.top, closed ? 8 : 0)
                            .frame(height: closed ? nil : 0)
                            .opacity(closed ? 1 : 0)
                    }
                }
                Button("Reorder") { reordering = true }
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            .padding(.top, 10)
            .padding(.bottom, 12)
            // Stored values change outside withAnimation, so the fold is tied to the value itself.
            .animation(Self.folding, value: storedCollapsed)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { _, now in
            withAnimation(.easeOut(duration: 0.2)) { scrolled = now }
        }
    }

    private static let folding = Animation.snappy(duration: 0.35, extraBounce: 0)

    private var reorderList: some View {
        List {
            ForEach(order) { section in
                Text(section.rawValue).font(.title3.bold())
                    .listRowBackground(Color.clear)
            }
            .onMove { from, to in
                var sections = order
                sections.move(fromOffsets: from, toOffset: to)
                storedOrder = sections.map(\.rawValue).joined(separator: ",")
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(.active))
    }

    private func place(of section: CollectionSection) -> CollectionPlace? {
        switch section {
        case .albums: .allAlbums
        case .days: .allDays
        case .people: data.people.isEmpty ? nil : .allPeople
        case .featured: .featured
        case .map: .map
        case .shared: .sharedAlbums
        default: nil
        }
    }

    private func title(of section: CollectionSection) -> some View {
        let closed = collapsed.contains(section.rawValue)
        return HStack {
            Button {
                if let place = place(of: section) { path.append(place) }
            } label: {
                HStack(spacing: 5) {
                    Text(section.rawValue).font(.title2.bold()).foregroundStyle(Color.primary)
                    if place(of: section) != nil {
                        Image(systemName: "chevron.forward").font(.body.bold()).foregroundStyle(.secondary)
                            .opacity(closed ? 0 : 1)
                    }
                }
            }
            .buttonStyle(.plain)
            // Not "disabled", which would grey the title out.
            .allowsHitTesting(!closed && place(of: section) != nil)
            Spacer()
            if section == .pinned && !closed {
                Button("Edit") { editingPins = true }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color(.secondarySystemBackground), in: .capsule)
            }
            Button {
                var now = collapsed
                if now.remove(section.rawValue) == nil { now.insert(section.rawValue) }
                withAnimation(Self.folding) { storedCollapsed = now.sorted().joined(separator: ",") }
            } label: {
                Image(systemName: "chevron.forward")
                    .font(.footnote.bold())
                    .rotationEffect(.degrees(closed ? 0 : 90))
                    .frame(width: 28, height: 28)
                    .background(Color(.secondarySystemBackground), in: .circle)
            }
            .accessibilityLabel(closed ? "Show \(section.rawValue)" : "Hide \(section.rawValue)")
        }
        .padding(.horizontal)
    }

    @ViewBuilder private func content(of section: CollectionSection, items: [LibraryItem]) -> some View {
        switch section {
        case .albums: albumRow(data.albums, items: items)
        case .days: dayRow(items)
        case .people: peopleRow
        case .pinned: pinnedRow(items)
        case .memories: memoryRow(items)
        case .trips: tripRow(items)
        case .map: mapCard(items)
        case .featured: featuredRow(items)
        case .media: mediaRows(items)
        case .utilities: utilityRows
        case .shared:
            let shared = data.albums.filter(\.shared)
            if shared.isEmpty {
                empty("person.2.crop.square.stack", "Shared Albums",
                      "Albums you share in Immich, or that are shared with you, appear here.")
            } else {
                albumRow(shared, items: items)
            }
        }
    }

    /// A row that scrolls sideways.
    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8, content: content)
                .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        .scrollClipDisabled()
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    private func empty(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: symbol).font(.title2)
            Spacer(minLength: 20)
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.footnote)
        }
        .foregroundStyle(.secondary)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
        .background(Color(.secondarySystemBackground).opacity(0.7), in: .rect(cornerRadius: 22))
        .padding(.horizontal)
    }

    @ViewBuilder private func albumRow(_ albums: [CollectionsData.Card], items: [LibraryItem]) -> some View {
        if albums.isEmpty {
            empty("rectangle.stack", data.albumsProblem == nil ? "No Albums" : "Albums Unavailable",
                  data.albumsProblem ?? "Albums you make in Immich appear here.")
        } else {
            let side = size == 0 ? width * 0.61 : tile
            row {
                ForEach(albums) { album in
                    NavigationLink(value: CollectionPlace.group(album.collection)) {
                        AlbumTile(card: album, item: cover(album, in: items), client: client, side: side)
                    }
                    .buttonStyle(.plain)
                    .modifier(AlbumMenu(store: store, card: album, cover: cover(album, in: items),
                                        open: { path.append(.group(album.collection)) }, changed: reload))
                }
            }
            .frame(height: side)
        }
    }

    private func cover(_ card: CollectionsData.Card, in items: [LibraryItem]) -> LibraryItem? {
        card.cover.flatMap { id in items.last { $0.id == id || $0.twin == id } }
    }

    @ViewBuilder private func dayRow(_ items: [LibraryItem]) -> some View {
        let today = items.filter { Calendar.current.isDateInToday($0.added) }
        let days = RecentDays.list(items, limit: 6)
        if today.isEmpty && days.isEmpty {
            empty("calendar", "No Recent Days", "Your latest days of photos appear here.")
        } else {
            row {
                if let last = today.last {
                    link(.savedToday, "Saved Today") { Collage(items: today, client: client) }
                        .id("today-\(last.id)")
                }
                ForEach(days, id: \.day) { day in
                    link(.day(day.day), CollectionPlace.day(day.day).title) {
                        Thumbnail(item: day.cover, client: client, pixels: 500)
                    }
                }
            }
            .frame(height: tile)
        }
    }

    private func link(_ place: CollectionPlace, _ title: String,
                      @ViewBuilder picture: () -> some View) -> some View {
        NavigationLink(value: place) {
            CollectionTile(title: title, side: tile, picture: picture)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var peopleRow: some View {
        if data.people.isEmpty {
            empty("person.fill", data.peopleProblem ? "People Unavailable" : "No People Yet",
                  data.peopleProblem ? "Your API key needs the person.read permission."
                                     : "People appear here once Immich has recognised faces.")
        } else {
            row {
                ForEach(data.people.prefix(20)) { person in
                    NavigationLink(value: CollectionPlace.group(person.collection)) {
                        PersonCard(person: person, client: client, width: tile)
                    }
                    .buttonStyle(.plain)
                    .modifier(PersonMenu(store: store, person: person,
                                         open: { path.append(.group(person.collection)) }, changed: reload))
                }
            }
            .frame(height: tile * PersonCard.shape)
        }
    }

    @ViewBuilder private func pinnedRow(_ items: [LibraryItem]) -> some View {
        // Albums that have since been deleted drop out.
        let keys = pinned.filter { key in
            PinnedItem(rawValue: key) != nil || data.albums.contains { Pins.key(album: $0.collection) == key }
                || data.people.contains { $0.pinKey == key }
        }
        if keys.isEmpty {
            empty("pin", "Nothing Pinned", "Tap Edit, or hold an album or a row, to keep it here.")
        } else {
            row {
                ForEach(keys, id: \.self) { key in
                    Group {
                        if let pin = PinnedItem(rawValue: key) {
                            pinCard(pin, items: items)
                        } else if let album = data.albums.first(where: { Pins.key(album: $0.collection) == key }) {
                            NavigationLink(value: CollectionPlace.group(album.collection)) {
                                AlbumTile(card: album, item: cover(album, in: items), client: client, side: tile)
                            }
                            .buttonStyle(.plain)
                        } else if let person = data.people.first(where: { $0.pinKey == key }) {
                            NavigationLink(value: CollectionPlace.group(person.collection)) {
                                CollectionTile(title: person.name, side: tile) { Face(person: person.id, client: client) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .contextMenu {
                        Button("Unpin", systemImage: "pin.slash", role: .destructive) {
                            withAnimation { storedPinned = Pins.toggled(key, in: storedPinned) }
                        }
                    } preview: {
                        pinPreview(key, items: items).environment(\.lifted, true)
                    }
                }
            }
            .frame(height: tile)
        }
    }

    @ViewBuilder private func pinPreview(_ key: String, items: [LibraryItem]) -> some View {
        if let pin = PinnedItem(rawValue: key) {
            pinCard(pin, items: items, side: 280)
                .background { TapOpens { open(pin.place, locked: pin.locked) } }
        } else if let album = data.albums.first(where: { Pins.key(album: $0.collection) == key }) {
            AlbumTile(card: album, item: cover(album, in: items), client: client, side: 280)
                .background { TapOpens { path.append(.group(album.collection)) } }
        } else if let person = data.people.first(where: { $0.pinKey == key }) {
            PersonCard(person: person, client: client, width: 220)
                .background { TapOpens { path.append(.group(person.collection)) } }
        }
    }

    private func pinCard(_ pin: PinnedItem, items: [LibraryItem], side: CGFloat? = nil) -> some View {
        // Nothing of a locked collection shows on the page.
        let matches = pin.locked ? [] : CollectionPage.items(for: pin.place, in: items, store: store)
        return Button {
            open(pin.place, locked: pin.locked)
        } label: {
            CollectionTile(title: pin.rawValue, side: side ?? tile) {
                if pin == .saved && !matches.isEmpty {
                    Collage(items: matches, client: client)
                } else if let last = matches.last {
                    Thumbnail(item: last, client: client, pixels: 500)
                } else {
                    Image(systemName: pin.symbol).font(.title2).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var pinEditor: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PinnedItem.allCases) { pinRow($0.rawValue, $0.rawValue) }
                }
                if !data.albums.isEmpty {
                    Section("Albums") {
                        ForEach(data.albums) { pinRow($0.collection.name, Pins.key(album: $0.collection)) }
                    }
                }
            }
            .navigationTitle("Pinned")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { editingPins = false } }
        }
        .presentationDetents([.medium, .large])
    }

    private func pinRow(_ name: String, _ key: String) -> some View {
        Button {
            storedPinned = Pins.toggled(key, in: storedPinned)
        } label: {
            HStack {
                Text(name).foregroundStyle(.primary)
                Spacer()
                if pinned.contains(key) { Image(systemName: "checkmark") }
            }
        }
    }

    @ViewBuilder private func mapCard(_ items: [LibraryItem]) -> some View {
        if let region = PhotoSpot.home(of: items) {
            MapCard(items: items, client: client, region: region) { path.append(.map) }
        } else {
            empty("map", "No Places Yet", "Photos that know where they were taken appear on a map here.")
        }
    }

    /// The same day in earlier years.
    @ViewBuilder private func memoryRow(_ items: [LibraryItem]) -> some View {
        let calendar = Calendar.current
        let now = calendar.dateComponents([.year, .month, .day], from: .now)
        let memories = Dictionary(grouping: items.filter {
            let then = calendar.dateComponents([.year, .month, .day], from: $0.date)
            return then.month == now.month && then.day == now.day && then.year != now.year
        }) { calendar.startOfDay(for: $0.date) }
        if memories.isEmpty {
            empty("clock.arrow.circlepath", "No Memories Today",
                  "Photos taken on this date in earlier years appear here.")
        } else {
            row {
                ForEach(memories.keys.sorted(by: >), id: \.self) { day in
                    if let photo = memories[day]?.first {
                        link(.day(day), CollectionPlace.day(day).title) {
                            Thumbnail(item: photo, client: client, pixels: 500)
                        }
                    }
                }
            }
            .frame(height: tile)
        }
    }

    /// Places away from the one most photos were taken in.
    @ViewBuilder private func tripRow(_ items: [LibraryItem]) -> some View {
        let cities = Dictionary(grouping: items.filter { $0.city != nil }) { $0.city! }
        let home = cities.max { $0.value.count < $1.value.count }?.key
        let trips = cities.filter { $0.key != home && $0.value.count >= 5 }
            .sorted { $0.value.last!.date > $1.value.last!.date }.prefix(12)
        if trips.isEmpty {
            empty("suitcase.fill", "No Trips Yet",
                  "Places away from where you take most photos appear here.")
        } else {
            row {
                ForEach(Array(trips), id: \.key) { city, photos in
                    link(.trip(city: city), city) {
                        Thumbnail(item: photos.last!, client: client, pixels: 500)
                    }
                }
            }
            .frame(height: tile)
        }
    }

    @ViewBuilder private func featuredRow(_ items: [LibraryItem]) -> some View {
        let featured = CollectionPage.items(for: .featured, in: items, store: store)
        if featured.isEmpty {
            empty("sparkles", "No Featured Photos", "Your favorite photos are featured here.")
        } else {
            row {
                ForEach(featured.suffix(12).reversed()) { item in
                    NavigationLink(value: CollectionPlace.featured) {
                        CollectionTile(title: "", side: tile) { Thumbnail(item: item, client: client, pixels: 500) }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { featuredMenu(item) } preview: {
                        ItemPreview(item: item, client: client, tallest: 230) { instantly { opened = Opened(id: item.id) } }
                    }
                }
            }
            .frame(height: tile)
        }
    }

    @ViewBuilder private func featuredMenu(_ item: LibraryItem) -> some View {
        Button("Copy", systemImage: "doc.on.doc") { act { try await store.copy(item) } }
        Button("Share", systemImage: "square.and.arrow.up") {
            exporter.share([item], client: client)
        }
        Button(item.isFavorite ? "Unfavorite" : "Favorite", systemImage: item.isFavorite ? "heart.slash" : "heart") {
            act { try await store.toggleFavorite(item) }
        }
        Button("Hide", systemImage: "eye.slash") {
            // iOS shows its own confirmation for iPhone photos.
            if item.isOnDevice { act { try await store.hide(item) } } else { hiding = item }
        }
        Button("Show in Library", systemImage: "photo.on.rectangle") { store.reveal = item.id }
        Divider()
        Menu("Add to Album", systemImage: "rectangle.stack.badge.plus") {
            ForEach(item.isOnDevice ? store.deviceAlbums : store.serverAlbums) { album in
                Button(album.name) {
                    let collection = SearchCollection(kind: .album, name: album.name, key: album.id,
                                                      onDevice: item.isOnDevice)
                    act {
                        try await store.change(collection, adding: true, [item])
                        await reload()
                    }
                }
            }
        }
        Button("New Album", systemImage: "rectangle.stack") {
            albumName = ""
            albumFor = item
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) {
            if item.isOnDevice { act { try await store.delete(item) } } else { trashing = item }
        }
        Button("Remove from Featured Photos", systemImage: "rectangle.badge.minus", role: .destructive) {
            withAnimation { store.stopFeaturing([item.id, item.immichID].compactMap { $0 }) }
        }
        if item.immichID != nil {
            Button("Don’t Feature This Person", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
                act { try await store.stopFeaturingPeople(in: item) }
            }
        }
    }

    private func mediaRows(_ items: [LibraryItem]) -> some View {
        columns([
            [(.videos, "video", false), (.screenshots, "camera.viewfinder", false),
             (.screenRecordings, "record.circle", false)],
        ])
    }

    private var utilityRows: some View {
        columns([
            [(.hidden, "eye.slash", true), (.deleted, "trash", true), (.favorites, "heart", false)],
            [(.recentlySaved, "square.and.arrow.down", false), (.recentlyViewed, "eye", false),
             (.recentlyEdited, "slider.horizontal.3", false)],
        ])
    }

    /// Short rows in columns that scroll sideways.
    private func columns(_ groups: [[(place: CollectionPlace, symbol: String, locked: Bool)]]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(groups.indices, id: \.self) { group in
                    VStack(spacing: 5) {
                        ForEach(groups[group], id: \.place) { entry in
                            Button {
                                open(entry.place, locked: entry.locked)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: entry.symbol).foregroundStyle(.secondary).frame(width: 22)
                                    Text(entry.place.title)
                                    Spacer()
                                    if entry.locked {
                                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .frame(width: max(width * 0.6, 100), height: 40)
                                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 10))
                                .contentShape(.rect)
                                .contentShape(.contextMenuPreview, .rect(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                // The titles of these places are the pinned keys.
                                let key = entry.place.title
                                let isPinned = pinned.contains(key)
                                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                                    withAnimation { storedPinned = Pins.toggled(key, in: storedPinned) }
                                }
                            }
                        }
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        .scrollClipDisabled()
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    /// The locked ones ask for Face ID or the passcode first.
    private func open(_ place: CollectionPlace, locked: Bool) {
        // The lock can be switched off in the Settings app.
        let locked = locked && (UserDefaults.standard.object(forKey: "useFaceID") as? Bool ?? true)
        guard locked else {
            path.append(place)
            return
        }
        Task {
            let context = LAContext()
            var problem: NSError?
            // An iPhone with no passcode has nothing to ask for.
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
                path.append(place)
                return
            }
            let allowed = (try? await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "View \(place.title)")) == true
            if allowed { path.append(place) }
        }
    }
}
