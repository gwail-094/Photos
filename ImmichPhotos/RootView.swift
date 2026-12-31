import SwiftUI

struct RootView: View {
    let client: ImmichClient
    @State private var store: LibraryStore
    @State private var search = ""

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
            Tab("Search", systemImage: "magnifyingglass", role: .prominent) {
                NavigationStack {
                    ContentUnavailableView("Search", systemImage: "magnifyingglass",
                                           description: Text("Search is coming later."))
                        .navigationTitle("Search")
                }
                .searchable(text: $search)
            }
        }
        .task { await store.load() }
    }
}
