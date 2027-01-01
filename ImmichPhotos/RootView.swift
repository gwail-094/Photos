import SwiftUI

struct RootView: View {
    let client: ImmichClient
    @State private var store: LibraryStore
    @State private var search = ""
    @State private var tab = Screen.library
    @State private var bar = LibraryBarState()
    private enum Screen { case library, collections, search }
    /// Counts presses of the keyboard's search key.
    @State private var submitted = 0

    init(client: ImmichClient) {
        self.client = client
        _store = State(initialValue: LibraryStore(client: client))
    }

    var body: some View {
        // The system reports a press on the tab already showing by setting it again.
        TabView(selection: Binding(get: { tab }, set: { new in
            if new == .library && tab == .library { bar.bottomRequests += 1 }
            tab = new
        })) {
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
        // Scrolling back into older photos folds the tabs, as in Photos.
        .tabBarMinimizeBehavior(tab == .library ? .onScrollUp : .never)
        .tabViewBottomAccessory(isEnabled: tab == .library && bar.folded && !bar.selecting) {
            ScaleAccessory(state: bar)
        }
        // Choosing Search goes straight to typing, as in Photos.
        .tabViewSearchActivation(.searchTabSelection)
        .onChange(of: store.reveal) { _, id in if id != nil { tab = .library } }
        .task { await store.load() }
    }
}
