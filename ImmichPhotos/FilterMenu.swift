import SwiftUI

/// The sort, filter and view options menu, laid out like the one in Photos.
struct FilterMenu: View {
    let store: LibraryStore
    @Binding var columnCount: Int
    @Binding var aspectGrid: Bool
    let steps: [Int]
    let zoom: (Int) -> Void
    let signOut: () -> Void

    var body: some View {
        @Bindable var store = store
        Menu {
            ControlGroup {
                sortButton("Added", "clock", .added)
                sortButton("Captured", "camera", .captured)
            }

            Section("Filter:") {
                Toggle("All Items", systemImage: "square.grid.3x3",
                       isOn: Binding(get: { store.categories.isEmpty }, set: { _ in store.categories = [] }))
                ForEach([LibraryCategory.favorites, .edited, .notInAlbum], id: \.self) { category($0) }
                Menu("Media Types", systemImage: "photo.on.rectangle") {
                    ForEach([LibraryCategory.photos, .videos, .screenshots], id: \.self) { category($0) }
                }
            }

            if !activeSymbols.isEmpty {
                Section {
                    Button("Remove Filter", systemImage: "minus.circle") {
                        store.categories = []
                        store.source = .all
                    }
                }
            }

            Section {
                Menu("View Options") {
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(-1) }
                        .disabled(columnCount == steps.first)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(1) }
                        .disabled(columnCount == steps.last)
                    Button(aspectGrid ? "Square Photo Grid" : "Aspect Ratio Grid",
                           systemImage: aspectGrid ? "square.grid.3x3" : "arrow.up.and.down.square") {
                        aspectGrid.toggle()
                    }
                    Section("Show:") {
                        Toggle("Screenshots", systemImage: "camera.viewfinder", isOn: $store.showScreenshots)
                    }
                }
                Menu("Immich", systemImage: "server.rack") {
                    Picker("Show", selection: $store.source) {
                        ForEach(LibrarySource.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Divider()
                    Button("Reload", systemImage: "arrow.clockwise") {
                        Task { await store.loadServer() }
                    }
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive,
                           action: signOut)
                }
            }
        } label: {
            // Only the label changes with the filters. Swapping the button style would
            // replace the button and close the open menu.
            Image(systemName: activeSymbol)
                .foregroundStyle(activeSymbols.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                .frame(width: 30, height: 30)
                .background {
                    Circle().fill(.blue).padding(-4)
                        .opacity(activeSymbols.isEmpty ? 0 : 1)
                }
        }
        .menuOrder(.fixed)
        // Taps change the grid behind; only tapping outside closes the menu.
        .menuActionDismissBehavior(.disabled)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Filter")
    }

    /// The symbols of everything that is narrowing the grid, the Immich source included.
    private var activeSymbols: [String] {
        var symbols = store.categories.map(\.filledSymbol)
        switch store.source {
        case .all: break
        case .device: symbols.append("iphone")
        case .serverOnly: symbols.append("cloud.fill")
        }
        return symbols
    }

    /// One filter shows its own symbol; none or several show the filter symbol.
    private var activeSymbol: String {
        activeSymbols.count == 1 ? activeSymbols[0] : "line.3.horizontal.decrease"
    }

    private func sortButton(_ title: String, _ symbol: String, _ sort: LibrarySort) -> some View {
        Toggle(title, systemImage: symbol,
               isOn: Binding(get: { store.sort == sort }, set: { _ in store.sort = sort }))
    }

    private func category(_ category: LibraryCategory) -> some View {
        Toggle(category.rawValue, systemImage: category.symbol, isOn: Binding(
            get: { store.categories.contains(category) },
            set: { on in
                if on { store.categories.insert(category) } else { store.categories.remove(category) }
            }))
    }
}
