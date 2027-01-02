import SwiftUI

struct RootView: View {
    let client: ImmichClient
    @State private var store: LibraryStore
    @State private var search = ""
    @State private var tab = Screen.library
    @State private var bar = LibraryBarState()
    @Environment(\.scenePhase) private var phase
    /// The library has loaded, so a search from Siri can be answered in full.
    @State private var ready = false
    private enum Screen { case library, collections, search }
    /// Counts presses of the keyboard's search key.
    @State private var submitted = 0

    init(client: ImmichClient) {
        self.client = client
        _store = State(initialValue: LibraryStore(client: client))
    }

    var body: some View {
        TabView(selection: selection) {
            Tab("Library", systemImage: "photo.fill.on.rectangle.fill", value: Screen.library) {
                NavigationStack {
                    LibraryView(store: store, client: client, bar: bar)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            Tab("Collections", systemImage: "rectangle.stack.fill", value: Screen.collections) {
                CollectionsView(store: store, client: client)
            }
            Tab("Search", systemImage: "magnifyingglass", value: Screen.search, role: .search) {
                SearchView(store: store, client: client, text: $search, submitted: submitted)
                    .searchable(text: $search, prompt: "Search your library")
                    .onSubmit(of: .search) { submitted += 1 }
            }
        }
        // Choosing Search goes straight to typing, as in Photos.
        .tabViewSearchActivation(.searchTabSelection)
        .onChange(of: store.reveal) { _, id in if id != nil { tab = .library } }
        .task {
            await store.load()
            ready = true
            backUp()
        }
        .onChange(of: SiriSearch.shared.count) { showAsked() }
        .onChange(of: ready) { showAsked() }
        // Also picks up what was changed in the Settings app meanwhile.
        .onChange(of: phase) {
            if phase == .active { backUp() }
            if phase == .background {
                Backup.shared.holdOn()
                Backup.shared.schedule()
            }
        }
        // New photos on the iPhone.
        .onChange(of: store.items.count(where: \.isOnDevice)) { backUp() }
        // Looks at the server again once a batch is through.
        .onChange(of: Backup.shared.running) { _, running in
            if !running && Backup.shared.uploads > 0 { Task { await store.loadServer() } }
        }
    }

    /// Pressing Library while it is showing goes to the newest photo.
    private var selection: Binding<Screen> {
        Binding(get: { tab }, set: { new in
            if new == .library && tab == .library { bar.bottomRequests += 1 }
            tab = new
        })
    }

    private func showAsked() {
        guard ready, let words = SiriSearch.shared.take() else { return }
        tab = .search
        search = words
        submitted += 1
    }

    private func backUp() {
        // Not before the library has matched up what Immich already has.
        guard !store.isLoading, !store.items.isEmpty else { return }
        Backup.shared.start(client, known: store.matched)
    }
}
