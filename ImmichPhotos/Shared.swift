import SwiftUI

/// Selects everything listed, and once everything is selected, none of it.
struct SelectAllButton: View {
    let ids: [String]
    @Binding var selected: Set<String>

    var body: some View {
        let every = Set(ids)
        let all = !every.isEmpty && every.isSubset(of: selected)
        Button(all ? "Deselect All" : "Select All") { selected = all ? [] : every }
            .buttonStyle(.glass)
    }
}

/// A header over a scrolling page with the same fade the library has behind its own.
private struct FadingTopBar<Bar: View>: ViewModifier {
    let bar: Bar
    @State private var scrolled = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { _, now in
                withAnimation(.easeOut(duration: 0.2)) { scrolled = now }
            }
            .safeAreaBar(edge: .top) {
                bar
                    .environment(\.colorScheme, scrolled ? .dark : colorScheme)
                    .background {
                        LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.3), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .padding(.bottom, -24)
                            .ignoresSafeArea()
                            .opacity(scrolled ? 1 : 0)
                            .allowsHitTesting(false)
                    }
            }
            // Keeps the status bar readable over the darkened top edge.
            .toolbarColorScheme(scrolled ? .dark : colorScheme, for: .navigationBar)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
    }
}

extension View {
    func fadingTopBar(@ViewBuilder _ bar: () -> some View) -> some View {
        modifier(FadingTopBar(bar: bar()))
    }
}
