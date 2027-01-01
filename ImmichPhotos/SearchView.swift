import SwiftUI

struct SearchView: View {
    let store: LibraryStore
    let client: ImmichClient
    @Binding var text: String
    let submitted: Int

    private enum Page: Hashable { case photos, collections }
    private enum Place: Hashable {
        case viewed, edited
        case collection(SearchCollection)
    }

    @State private var model = SearchModel()
    @State private var page = Page.photos
    @State private var filters = ResultFilters()
    @State private var path: [Place] = []
    @State private var explaining = false
    /// The last search that found something. Kept here because emptying the field clears
    /// the results before it can be recorded.
    @State private var found: LibraryStore.RecentSearch?
    @State private var cardSide: CGFloat = 120

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if query.isEmpty {
                    recents
                } else if page == .photos && !model.answered.isEmpty && !matching().isEmpty {
                    grid(key: "search-\(model.answered)", items: matching) { selecting, selected in
                        header(selecting: selecting, selected: selected)
                    }
                } else {
                    VStack(spacing: 0) {
                        header(selecting: .constant(false), selected: .constant([]))
                        if model.searching || model.answered.isEmpty {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if page == .collections && !model.collections.isEmpty {
                            collectionList
                        } else {
                            nothing
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Place.self) { PlaceView(store: store, client: client, place: $0) }
        }
        // A new question from Siri starts from the results, not a page opened earlier.
        .onChange(of: SiriSearch.shared.count) { path = [] }
        .task(id: text) { await model.search(text, store: store) }
        .onChange(of: model.answered) { _, answered in
            guard !answered.isEmpty, !model.matches.isEmpty || !model.collections.isEmpty else { return }
            found = .init(query: answered, cover: matching().first?.id)
        }
        // A search counts once something is done with it, not for every letter typed.
        .onChange(of: submitted) { remember(query) }
        .onChange(of: path) { remember(query) }
        .onChange(of: store.recentlyViewed.first?.id) { remember(query) }
        .onChange(of: text) { old, new in
            if new.isEmpty { remember(old.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    private func remember(_ words: String) {
        guard words.count >= 2, let found, words == found.query else { return }
        store.searched(found.query, cover: found.cover)
    }

    private func matching() -> [LibraryItem] {
        filters.apply(to: store.items.filter { model.matches.contains($0.id) }, in: store)
    }

    private func grid(key: String, items: @escaping () -> [LibraryItem],
                      header: @escaping (Binding<Bool>, Binding<Set<String>>) -> some View) -> some View {
        LibraryView(store: store, client: client, results: GridResults(
            key: "\(key)-\(filters)", items: items, columns: filters.columns,
            setColumns: { filters.columns = $0 },
            header: { AnyView(header($0, $1)) }))
    }

    private func header(selecting: Binding<Bool>, selected: Binding<Set<String>>) -> some View {
        let count = model.answered.isEmpty ? 0 : matching().count
        return VStack(alignment: .leading, spacing: 10) {
            ResultsTitle(title: "Search", store: store, filters: $filters, selecting: selecting, selected: selected,
                         items: matching, hasResults: count > 0 && page == .photos)
            if !selecting.wrappedValue {
                Button { explaining = true } label: {
                    Label("What gets searched", systemImage: "info.circle")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $explaining) {
                    Text("Immich photos are found by what's in them, their text, names, people and keywords. Photos that are only on this iPhone are found by date and kind.")
                        .font(.footnote)
                        .padding()
                        .frame(width: 280)
                        .fixedSize(horizontal: false, vertical: true)
                        .presentationCompactAdaptation(.popover)
                }
            }
            Picker("Show", selection: $page) {
                Text("Photos (\(count))").tag(Page.photos)
                Text("Collections (\(model.collections.count))").tag(Page.collections)
            }
            .pickerStyle(.segmented)
            if let problem = model.problem {
                Text("Immich couldn't search picture content. \(problem)").font(.caption).foregroundStyle(.red)
            }
            if page == .photos && count > 0 {
                Text("\(count) Result\(count == 1 ? "" : "s")").font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private var nothing: some View {
        ContentUnavailableView {
            Label("No Results", systemImage: "magnifyingglass")
        } description: {
            Text("Nothing matches “\(model.answered)”.")
        } actions: {
            if page == .collections && !matching().isEmpty {
                Button("View Photo Results") { page = .photos }
            }
        }
    }

    private var collectionList: some View {
        List(model.collections) { collection in
            NavigationLink(value: Place.collection(collection)) {
                Label {
                    VStack(alignment: .leading) {
                        Text(collection.name)
                        Text(collection.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: collection.symbol)
                }
            }
        }
        .listStyle(.plain)
    }

    private var recents: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Search").font(.largeTitle.bold()).padding(.horizontal)
                let searches = store.recentSearches
                let viewed = store.recentlyViewed, edited = store.recentlyEdited
                if !searches.isEmpty || !viewed.isEmpty || !edited.isEmpty {
                    HStack {
                        Text("Recents").font(.title2.bold())
                        Spacer()
                        Button { store.clearRecents() } label: {
                            Text("Clear").fontWeight(.semibold).frame(height: 30).padding(.horizontal, 4)
                        }
                        .buttonStyle(.glass)
                        .foregroundStyle(.blue)
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(searches, id: \.self) { search in
                                Button { (text, page) = (search.query, .photos) } label: {
                                    card("“\(search.query)”") {
                                        if let item = search.cover.flatMap(store.item) {
                                            Thumbnail(item: item, client: client, pixels: 400)
                                        } else {
                                            Color(.secondarySystemBackground)
                                        }
                                    }
                                }
                            }
                            if !viewed.isEmpty {
                                NavigationLink(value: Place.viewed) {
                                    card("Recently Viewed") { collage(viewed) }
                                }
                            }
                            if let last = edited.first {
                                NavigationLink(value: Place.edited) {
                                    card("Recently Edited") {
                                        Thumbnail(item: last, client: client, pixels: 400, fit: true)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                    .contentMargins(.horizontal, 16, for: .scrollContent)
                    .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Three cards across.
        .onGeometryChange(for: CGFloat.self) { ($0.size.width - 56) / 3 } action: { cardSide = max($0, 1) }
    }

    /// The latest few, in as many columns as can be filled.
    private func collage(_ items: [LibraryItem]) -> some View {
        let across = items.count >= 9 ? 3 : items.count >= 4 ? 2 : 1
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: across), spacing: 1) {
            ForEach(items.prefix(across * across)) { item in
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { Thumbnail(item: item, client: client, pixels: 150) }
                    .clipped()
            }
        }
    }

    private func card(_ title: String, @ViewBuilder picture: () -> some View) -> some View {
        Color.clear
            .frame(width: cardSide, height: cardSide)
            .overlay { picture() }
            .clipped()
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .padding(12)
            }
            .clipShape(.rect(cornerRadius: 18))
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }

    /// A recent list or a collection, opened from the search page.
    private struct PlaceView: View {
        let store: LibraryStore
        let client: ImmichClient
        let place: Place

        @Environment(\.dismiss) private var dismiss
        @State private var members: Set<String>?
        @State private var filters = ResultFilters()

        private var title: String {
            switch place {
            case .viewed: "Recently Viewed"
            case .edited: "Recently Edited"
            case .collection(let collection): collection.name
            }
        }

        private func items() -> [LibraryItem] {
            let list: [LibraryItem] = switch place {
            case .viewed: store.recentlyViewed
            case .edited: store.recentlyEdited
            case .collection: store.items.filter { members?.contains($0.id) == true }
            }
            return filters.apply(to: list, in: store)
        }

        var body: some View {
            if case .collection(let collection) = place, collection.kind == .album {
                AlbumPage(store: store, client: client, album: collection) {}
            } else {
                page
            }
        }

        private var page: some View {
            Group {
                if case .collection = place, members == nil {
                    ProgressView()
                } else {
                    LibraryView(store: store, client: client, results: GridResults(
                        key: "\(title)-\(filters)", items: items, columns: filters.columns,
                        setColumns: { filters.columns = $0 },
                        header: { selecting, selected in
                            AnyView(ResultsTitle(title: title, store: store, filters: $filters, selecting: selecting,
                                                 selected: selected, items: items, hasResults: true, back: { dismiss() })
                                .padding(.horizontal)
                                .padding(.bottom, 6))
                        }))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden()
            .background(SwipeBack())
            .task {
                if case .collection(let collection) = place {
                    members = await SearchModel.members(of: collection, store: store)
                }
            }
        }
    }
}

/// The sort and filters of one set of results, kept apart from the library's.
struct ResultFilters: CustomStringConvertible {
    var source = LibrarySource.all
    var sort = LibrarySort.captured
    var categories: Set<LibraryCategory> = []
    var screenshots = true
    var columns = 3
    var aspectGrid = false
    var largeCover = true

    var description: String {
        "\(source)-\(sort)-\(categories.map(\.rawValue).sorted())-\(screenshots)"
    }

    @MainActor func apply(to list: [LibraryItem], in store: LibraryStore) -> [LibraryItem] {
        store.filtered(list, source: source, categories: categories, sort: sort, screenshots: screenshots)
    }
}

/// The large title with the menu and Select, or with Select All while selecting.
struct ResultsTitle: View {
    let title: String
    let store: LibraryStore
    @Binding var filters: ResultFilters
    @Binding var selecting: Bool
    @Binding var selected: Set<String>
    let items: () -> [LibraryItem]
    let hasResults: Bool
    var back: (() -> Void)?
    var subtitle: String?
    /// A menu for the selection, shown beside the title instead of "Select All".
    var actions: (() -> AnyView)?

    var body: some View {
        HStack {
            if selecting {
                if let actions {
                    if let back { backButton(back) }
                    titleBlock
                    Spacer()
                    actions()
                } else {
                    SelectAllButton(ids: items().map(\.id), selected: $selected)
                    Spacer()
                }
                Button { selecting = false; selected = [] } label: {
                    Image(systemName: "xmark").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Cancel")
            } else {
                if let back { backButton(back) }
                titleBlock
                Spacer()
                if hasResults || !filters.categories.isEmpty || filters.source != .all {
                    FilterMenu(categories: $filters.categories, sort: $filters.sort, source: $filters.source,
                               screenshots: $filters.screenshots, columnCount: $filters.columns,
                               aspectGrid: $filters.aspectGrid, steps: [1, 3, 5, 7],
                               // Beside a menu of actions, the dots would be taken for it.
                               idleSymbol: actions == nil ? "ellipsis" : "line.3.horizontal.decrease",
                               zoom: { step in
                                   let steps = [1, 3, 5, 7]
                                   let at = steps.firstIndex(of: filters.columns) ?? 1
                                   filters.columns = steps[min(max(at + step, 0), steps.count - 1)]
                               })
                    Button { selecting = true; selected = [] } label: {
                        Text("Select").frame(height: 30).padding(.horizontal, 4)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .frame(minHeight: 44)
        .onChange(of: filters.categories) { _, categories in
            if categories.contains(.notInAlbum) { Task { await store.prepare() } }
        }
    }

    private func backButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "chevron.backward").frame(width: 30, height: 30) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Back")
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(back == nil ? .largeTitle.bold() : .title2.bold()).lineLimit(1)
                .minimumScaleFactor(0.7)
            if let subtitle {
                Text(subtitle).font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
