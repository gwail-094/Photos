import SwiftUI

/// The sort, filter and view options menu, laid out like the one in Photos.
struct FilterMenu: View {
    @Binding var categories: Set<LibraryCategory>
    @Binding var sort: LibrarySort
    @Binding var source: LibrarySource
    @Binding var screenshots: Bool
    @Binding var columnCount: Int
    @Binding var aspectGrid: Bool
    let steps: [Int]
    /// Shown while nothing is filtered.
    var idleSymbol = "line.3.horizontal.decrease"
    let zoom: (Int) -> Void
    var largeCover: Binding<Bool>?
    /// Inside a capsule shared with another button, so without glass of its own.
    var joined = false
    /// Years, Months and All, which only the library itself has.
    var scale: Binding<LibraryScale>?

    var body: some View {
        Menu {
            ControlGroup {
                sortButton("Added", "clock", .added)
                sortButton("Captured", "camera", .captured)
            }

            Section("Filter:") {
                Toggle("All Items", systemImage: "square.grid.3x3",
                       isOn: Binding(get: { categories.isEmpty }, set: { _ in categories = [] }))
                ForEach([LibraryCategory.favorites, .edited, .notInAlbum], id: \.self) { category($0) }
                Menu("Media Types", systemImage: "photo.on.rectangle") {
                    ForEach([LibraryCategory.photos, .videos, .screenshots], id: \.self) { category($0) }
                }
            }

            if !activeSymbols.isEmpty {
                Section {
                    Button("Remove Filter", systemImage: "minus.circle") {
                        categories = []
                        source = .all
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
                        Toggle("Screenshots", systemImage: "camera.viewfinder", isOn: $screenshots)
                        if let largeCover {
                            Toggle("Large Album Cover", systemImage: "play.rectangle", isOn: largeCover)
                        }
                    }
                }
            }

            if let scale {
                Section {
                    // Side by side, so the whole menu still fits on the screen.
                    ControlGroup {
                        ForEach(LibraryScale.allCases) { option in
                            Toggle(option.rawValue, isOn: Binding(
                                get: { scale.wrappedValue == option }, set: { _ in scale.wrappedValue = option }))
                        }
                    }
                    .controlGroupStyle(.compactMenu)
                }
                // These change the whole page, so the menu gets out of the way.
                .menuActionDismissBehavior(.enabled)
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
        .modifier(FilterButtonStyle(joined: joined))
        .accessibilityLabel("Filter")
    }

    /// The symbols of everything that is narrowing the grid, the Immich source included.
    private var activeSymbols: [String] {
        var symbols = categories.map(\.filledSymbol)
        switch source {
        case .all: break
        case .device: symbols.append("iphone")
        case .serverOnly: symbols.append("cloud.fill")
        }
        return symbols
    }

    /// One filter shows its own symbol; none or several show the filter symbol.
    private var activeSymbol: String {
        activeSymbols.count == 1 ? activeSymbols[0] : activeSymbols.isEmpty ? idleSymbol : "line.3.horizontal.decrease"
    }

    private func sortButton(_ title: String, _ symbol: String, _ order: LibrarySort) -> some View {
        Toggle(title, systemImage: symbol,
               isOn: Binding(get: { sort == order }, set: { _ in sort = order }))
    }

    private func category(_ category: LibraryCategory) -> some View {
        Toggle(category.rawValue, systemImage: category.symbol, isOn: Binding(
            get: { categories.contains(category) },
            set: { on in
                if on { categories.insert(category) } else { categories.remove(category) }
            }))
    }
}

private struct FilterButtonStyle: ViewModifier {
    let joined: Bool

    func body(content: Content) -> some View {
        if joined {
            content.buttonStyle(.plain)
        } else {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        }
    }
}
