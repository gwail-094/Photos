import SwiftUI

struct RootView: View {
    let client: ImmichClient
    @State private var store: LibraryStore
    @State private var search = ""
    /// Counts presses of the keyboard's search key.
    @State private var submitted = 0

    init(client: ImmichClient) {
        self.client = client
        _store = State(initialValue: LibraryStore(client: client))
    }

    var body: some View {
        TabView {
            Tab("Library", systemImage: "photo.fill.on.rectangle.fill") {
                NavigationStack {
                    LibraryView(store: store, client: client)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            Tab("Collections", systemImage: "rectangle.stack.fill") {
                NavigationStack {
                    ContentUnavailableView("Collections", systemImage: "rectangle.stack",
                                           description: Text("Albums are coming next."))
                        .navigationTitle("Collections")
                }
            }
            Tab("Search", systemImage: "magnifyingglass", role: .search) {
                SearchView(store: store, client: client, text: $search, submitted: submitted)
                    .searchable(text: $search, prompt: "Search your library")
                    .onSubmit(of: .search) { submitted += 1 }
            }
        }
        // Choosing Search goes straight to typing, as in Photos.
        .tabViewSearchActivation(.searchTabSelection)
        .task { await store.load() }
    }
}
