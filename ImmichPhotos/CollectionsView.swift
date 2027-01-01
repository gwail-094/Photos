import LocalAuthentication
import SwiftUI

struct CollectionsView: View {
    let store: LibraryStore
    let client: ImmichClient

    @Environment(Session.self) private var session
    @AppStorage("collectionOrder") private var storedOrder = ""
    @AppStorage("collectionsCollapsed") private var storedCollapsed = ""
    @AppStorage("collectionPinned") private var storedPinned = "Favorites,Recently Saved,Videos"
    /// 0 is one large card at a time, 1 small tiles, 2 medium ones.
    @AppStorage("collectionSize") private var size = 0

    @State private var data = CollectionsData()
    @State private var path: [CollectionPlace] = []
    @State private var reordering = false
    @State private var editingPins = false
    @State private var width: CGFloat = 400
    @State private var scrolled = false

    private var order: [CollectionSection] {
        let saved = storedOrder.split(separator: ",").compactMap { CollectionSection(rawValue: String($0)) }
        return saved + CollectionSection.allCases.filter { !saved.contains($0) }
    }
    private var collapsed: Set<String> { Set(storedCollapsed.split(separator: ",").map(String.init)) }
    private var pinned: [PinnedItem] {
        storedPinned.split(separator: ",").compactMap { PinnedItem(rawValue: String($0)) }
    }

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
                case .allAlbums: AlbumGrid(store: store, client: client, data: $data, sharedOnly: false)
                case .sharedAlbums: AlbumGrid(store: store, client: client, data: $data, sharedOnly: true)
                case .allPeople: PeopleGrid(client: client, people: data.people)
                case .allDays: DayGrid(store: store, client: client)
                default: CollectionPage(store: store, client: client, place: place)
                }
            }
        }
        // Again once the photos are in, as the covers come from among them.
        .task(id: store.isLoading) { await reload() }
        .sheet(isPresented: $editingPins) { pinEditor }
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
                    Button("Show All") { storedCollapsed = "" }
                    Button("Collapse All") {
                        storedCollapsed = CollectionSection.allCases.map(\.rawValue).joined(separator: ",")
                    }
                    Divider()
                    Button("Reorder") { reordering = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("More")

                Menu {
                    Button("Reload", systemImage: "arrow.clockwise") {
                        Task {
                            await store.loadServer()
                            await reload()
                        }
                    }
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right",
                           role: .destructive, action: session.logOut)
                } label: {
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
                .accessibilityLabel("Account")
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 4)
    }

    private var page: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                let items = store.items
                ForEach(order) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        title(of: section)
                        if !collapsed.contains(section.rawValue) { content(of: section, items: items) }
                        else { Divider().padding(.horizontal) }
                    }
                }
                Button("Reorder") { reordering = true }
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { _, now in
            withAnimation(.easeOut(duration: 0.2)) { scrolled = now }
        }
    }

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
                    Text(section.rawValue).font(.title2.bold())
                    if !closed && place(of: section) != nil {
                        Image(systemName: "chevron.forward").font(.body.bold()).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(closed || place(of: section) == nil)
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
                withAnimation(.snappy) { storedCollapsed = now.sorted().joined(separator: ",") }
            } label: {
                Image(systemName: closed ? "chevron.forward" : "chevron.down")
                    .font(.footnote.bold())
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
        }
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
            empty("rectangle.stack", "No Albums", "Albums on this iPhone and in Immich appear here.")
        } else {
            let side = size == 0 ? width * 0.61 : tile
            row {
                ForEach(albums) { album in
                    NavigationLink(value: CollectionPlace.group(album.collection)) {
                        AlbumTile(card: album, item: cover(album, in: items), client: client, side: side)
                    }
                    .buttonStyle(.plain)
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
                    NavigationLink(value: CollectionPlace.group(
                        SearchCollection(kind: .person, name: person.name.isEmpty ? "Unnamed" : person.name, key: person.id))) {
                        CollectionTile(title: person.name, side: tile) { Face(person: person.id, client: client) }
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: tile)
        }
    }

    @ViewBuilder private func pinnedRow(_ items: [LibraryItem]) -> some View {
        if pinned.isEmpty {
            empty("pin", "Nothing Pinned", "Tap Edit to choose what to keep here.")
        } else {
            row {
                ForEach(pinned) { pin in
                    let matches = CollectionPage.items(for: pin.place, in: items, store: store)
                    link(pin.place, pin.rawValue) {
                        if pin == .saved {
                            Collage(items: matches, client: client)
                        } else if let last = matches.last {
                            Thumbnail(item: last, client: client, pixels: 500)
                        } else {
                            Color(.secondarySystemBackground)
                        }
                    }
                }
            }
            .frame(height: tile)
        }
    }

    private var pinEditor: some View {
        NavigationStack {
            List(PinnedItem.allCases) { pin in
                Button {
                    var now = pinned
                    if let at = now.firstIndex(of: pin) { now.remove(at: at) } else { now.append(pin) }
                    storedPinned = now.map(\.rawValue).joined(separator: ",")
                } label: {
                    HStack {
                        Text(pin.rawValue).foregroundStyle(.primary)
                        Spacer()
                        if pinned.contains(pin) { Image(systemName: "checkmark") }
                    }
                }
            }
            .navigationTitle("Pinned")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { editingPins = false } }
        }
        .presentationDetents([.medium])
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
                }
            }
            .frame(height: tile)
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
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollIndicators(.hidden)
    }

    /// The locked ones ask for Face ID or the passcode first.
    private func open(_ place: CollectionPlace, locked: Bool) {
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
