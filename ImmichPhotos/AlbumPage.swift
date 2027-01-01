import SwiftUI

/// One album: a large cover with its name, and its photos underneath.
struct AlbumPage: View {
    let store: LibraryStore
    let client: ImmichClient
    let album: SearchCollection
    /// Tells the page behind to read the albums again.
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("collectionPinned") private var storedPinned = Pins.standard
    @State private var name = ""
    @State private var loaded = false
    @State private var own = Set<String>()
    /// Photos that are in the album but not in your own timeline.
    @State private var extra: [LibraryItem] = []
    @State private var problem: String?
    @State private var filters = ResultFilters()
    @State private var editing = false
    @State private var adding = false
    @State private var deletingAlbum = false
    @State private var removing = false
    @State private var chosen: [LibraryItem] = []
    @State private var slideshow: SlideshowRequest?
    @State private var error: String?
    @State private var exporter = Exporter()

    private func all() -> [LibraryItem] {
        let mine = store.items.filter { own.contains($0.id) }
        let known = Set(mine.compactMap(\.immichID))
        return (mine + extra.filter { $0.immichID.map(known.contains) != true }).sorted { $0.date < $1.date }
    }

    private func shown() -> [LibraryItem] { filters.apply(to: all(), in: store) }

    var body: some View {
        Group {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaBar(edge: .top) { PageTitle(title: name, back: { dismiss() }) }
            } else if let problem {
                ContentUnavailableView("Couldn't Load", systemImage: "exclamationmark.icloud",
                                       description: Text(problem))
                    .safeAreaBar(edge: .top) { PageTitle(title: name, back: { dismiss() }) }
            } else {
                page
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .background(SwipeBack())
        .task {
            name = album.name
            await reload()
        }
        .sheet(isPresented: $editing) {
            AlbumEditor(store: store, album: current, cover: all().last) { title in
                name = title
                await reload()
                changed()
            }
        }
        .sheet(isPresented: $adding) {
            AlbumPhotoPicker(store: store, album: current) {
                await reload()
                changed()
            }
        }
        .slideshow($slideshow, store: store, client: client)
        .sharing(exporter)
        .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        } message: {
            Text(error ?? "")
        }
    }

    private var current: SearchCollection {
        SearchCollection(kind: .album, name: name, key: album.key, onDevice: album.onDevice)
    }

    private var page: some View {
        LibraryView(store: store, client: client, results: GridResults(
            key: "\(album.id)-\(filters)", items: shown, columns: filters.columns,
            setColumns: { filters.columns = $0 },
            header: { selecting, selected in AnyView(header(selecting: selecting, selected: selected)) },
            cover: filters.largeCover && !all().isEmpty ? { AnyView(cover) } : nil,
            selectionBar: { selecting, selected in AnyView(selectionBar(selecting: selecting, selected: selected)) }))
        .overlay {
            if shown().isEmpty {
                ContentUnavailableView(all().isEmpty ? "No Photos" : "No Results", systemImage: "photo.on.rectangle")
            }
        }
    }

    private var countText: String {
        let count = shown().count
        return "\(count) Item\(count == 1 ? "" : "s")"
    }

    private var cover: some View {
        AlbumCover(items: shown(), client: client, title: name, count: countText,
                   covered: slideshow != nil) { play() }
    }

    private func play() {
        guard !shown().isEmpty else { return }
        slideshow = SlideshowRequest(items: shown(), title: name)
    }

    // MARK: Header

    private func header(selecting: Binding<Bool>, selected: Binding<Set<String>>) -> some View {
        HStack(spacing: 8) {
            if selecting.wrappedValue {
                SelectAllButton(ids: shown().map(\.id), selected: selected)
                Spacer()
                selectionMenu(selecting: selecting, selected: selected)
                circle("xmark", "Cancel") {
                    selecting.wrappedValue = false
                    selected.wrappedValue = []
                }
            } else {
                circle("chevron.backward", "Back") { dismiss() }
                if !filters.largeCover || all().isEmpty {
                    Text(name).font(.title2.bold()).lineLimit(1)
                }
                Spacer()
                FilterMenu(categories: $filters.categories, sort: $filters.sort, source: $filters.source,
                           screenshots: $filters.screenshots, columnCount: $filters.columns,
                           aspectGrid: $filters.aspectGrid, steps: [1, 3, 5, 7],
                           zoom: { step in
                               let steps = [1, 3, 5, 7]
                               let at = steps.firstIndex(of: filters.columns) ?? 1
                               filters.columns = steps[min(max(at + step, 0), steps.count - 1)]
                           }, largeCover: $filters.largeCover)
                albumMenu
                Button { selecting.wrappedValue = true; selected.wrappedValue = [] } label: {
                    Text("Select").frame(height: 30).padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private func circle(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 30, height: 30) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label)
    }

    private var albumMenu: some View {
        let key = Pins.key(album: current)
        let pinned = Pins.list(storedPinned).contains(key)
        return Menu {
            Section {
                Button { editing = true } label: {
                    Label(name, systemImage: "square.and.pencil")
                    Text(countText)
                }
            }
            Section {
                Button("Add Photos", systemImage: "plus") { adding = true }
                Button("Start Slideshow", systemImage: "play.rectangle") {
                    play()
                }
                .disabled(shown().isEmpty)
                Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                    storedPinned = Pins.toggled(key, in: storedPinned)
                }
            }
            Section {
                Button("Delete Album", systemImage: "trash", role: .destructive) {
                    // iOS asks for its own albums.
                    if album.onDevice { deleteAlbum() } else { deletingAlbum = true }
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Album")
        .alert("Delete “\(name)” from Immich? The photos stay in your library.",
                            isPresented: $deletingAlbum) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Album", role: .destructive) { deleteAlbum() }
        }
    }

    // MARK: Selecting

    private func picked(_ selected: Set<String>) -> [LibraryItem] { shown().filter { selected.contains($0.id) } }

    private func selectionMenu(selecting: Binding<Bool>, selected: Binding<Set<String>>) -> some View {
        SelectionMenu(store: store, client: client, exporter: exporter, items: picked(selected.wrappedValue),
                      current: current) {
            selecting.wrappedValue = false
            selected.wrappedValue = []
        } changed: {
            await reload()
            changed()
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }

    private func selectionBar(selecting: Binding<Bool>, selected: Binding<Set<String>>) -> some View {
        let items = picked(selected.wrappedValue)
        let done = {
            selecting.wrappedValue = false
            selected.wrappedValue = []
        }
        return HStack {
            circle("square.and.arrow.up", "Share") { exporter.share(items, client: client) }
            Spacer()
            ShowSelectedButton(client: client, items: items, selected: selected)
            Spacer()
            circle("trash", "Delete") {
                chosen = items
                removing = true
            }
            .alert("Do you want to delete these items or remove them from this album?",
                                isPresented: $removing) {
                Button("Cancel", role: .cancel) {}
                Button("Remove from Album") {
                    act(done) {
                        try await store.change(current, adding: false, chosen)
                        await reload()
                        changed()
                    }
                }
                Button("Delete", role: .destructive) {
                    act(done) {
                        try await store.delete(chosen)
                        await reload()
                        changed()
                    }
                }
            }
        }
        .disabled(items.isEmpty)
        .padding(.horizontal)
    }

    // MARK: Actions

    private func reload() async {
        if album.onDevice {
            own = store.deviceMembers(ofAlbum: album.key)
        } else {
            do {
                (own, extra) = try await store.albumItems(album.key)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
        loaded = true
    }

    private func deleteAlbum() {
        act({}) {
            try await store.delete(current)
            changed()
            dismiss()
        }
    }

    private func act(_ done: @escaping () -> Void, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                done()
            } catch {
                // Tapping "Don't Allow" on a system sheet isn't a failure.
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
        }
    }
}

/// The big picture at the top of an album. It moves on through the photos.
private struct AlbumCover: View {
    let items: [LibraryItem]
    let client: ImmichClient
    let title: String
    let count: String
    /// Something is shown over the page.
    let covered: Bool
    let play: () -> Void

    /// Scrolled out of sight, it stops moving on.
    @State private var visible = true

    @State private var turn = 0
    /// The picture showing, over the one it is dissolving from.
    @State private var layers: [(id: String, image: UIImage)] = []

    var body: some View {
        let height = (UIScreen.main.bounds.height * 0.56).rounded()
        let width = UIScreen.main.bounds.width
        // Newest first.
        let pictures = Array(items.suffix(20).reversed())
        let item = pictures.isEmpty ? nil : pictures[turn % pictures.count]
        ZStack {
            Color(.secondarySystemBackground)
            // The new one fades in over the old, which stays whole until it is covered.
            ForEach(layers, id: \.id) { layer in
                Color.clear
                    .overlay { Image(uiImage: layer.image).resizable().scaledToFill() }
                    .clipped()
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .allowsHitTesting(false)
        // Pulling down past the top stretches the picture instead of showing a gap.
        .visualEffect { content, proxy in
            let pulled = max(proxy.frame(in: .scrollView).minY, 0)
            return content.scaleEffect(1 + pulled / height, anchor: .bottom)
        }
        .overlay {
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.largeTitle.bold()).lineLimit(2)
                    Label(count, systemImage: "rectangle.stack").font(.footnote.weight(.semibold))
                }
                .foregroundStyle(.white)
                Spacer()
                button("play.fill", "Start Slideshow", action: play)
            }
            .padding(16)
        }
        .task(id: item?.id) {
            // Loaded first, so that there is something to dissolve into.
            guard let item, layers.last?.id != item.id,
                  let image = await SlidePicture.load(item, client: client), !Task.isCancelled else { return }
            let next = layers.filter { $0.id != item.id }.suffix(1)
            layers = Array(next)
            withAnimation(.easeInOut(duration: 1.2)) { layers.append((item.id, image)) }
        }
        .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
        .task(id: visible && !covered) {
            guard visible && !covered else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { turn += 1 }
            }
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 30, height: 30) }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .environment(\.colorScheme, .dark)
            .accessibilityLabel(label)
    }
}
