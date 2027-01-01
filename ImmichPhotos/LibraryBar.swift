import SwiftUI

/// How the library is laid out: by year, by month, or every photo.
enum LibraryScale: String, CaseIterable, Identifiable {
    case years = "Years", months = "Months", all = "All"
    var id: Self { self }
}

/// What the library and the bars around it share.
@MainActor @Observable
final class LibraryBarState {
    /// Has scrolled back into older photos, which brings up Years, Months and All.
    var folded = false
    var scale = LibraryScale.all
    var selecting = false
    /// Counts presses of Library while it is already showing.
    var bottomRequests = 0
}

/// The Library's own bar, which the system's tab bar can't do: the tabs fold into one button
/// once the grid is scrolled, and Years, Months and All come out of it.
struct LibraryBar: View {
    let collapsed: Bool
    @Binding var scale: LibraryScale
    /// Library pressed while already showing.
    let newest: () -> Void
    let expand: () -> Void
    let collections: () -> Void
    let search: () -> Void

    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: collapsed ? 14 : 0) {
                if collapsed {
                    Button(action: expand) {
                        Image(systemName: "photo.fill.on.rectangle.fill")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.blue)
                            .frame(width: 50, height: 50)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("tabs", in: glass)
                    .accessibilityLabel("Show Tabs")

                    ScalePicker(scale: $scale)
                        .frame(height: 50)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .glassEffectID("scales", in: glass)
                } else {
                    HStack(spacing: 0) {
                        tab("Library", "photo.fill.on.rectangle.fill", selected: true, action: newest)
                        tab("Collections", "rectangle.stack.fill", selected: false, action: collections)
                    }
                    .padding(4)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("tabs", in: glass)
                    Spacer()
                }

                Button(action: search) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: collapsed ? 21 : 24, weight: .medium))
                        .frame(width: collapsed ? 50 : 62, height: collapsed ? 50 : 62)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("search", in: glass)
                .accessibilityLabel("Search")
            }
        }
        .padding(.horizontal, collapsed ? 28 : 21)
        .frame(height: 62)
    }

    private func tab(_ title: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(height: 24)
                Text(title).font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(selected ? AnyShapeStyle(.blue) : AnyShapeStyle(.primary))
            .frame(width: 90, height: 54)
            .background(selected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Years, Months and All. Tap one, or slide across them.
private struct ScalePicker: View {
    @Binding var scale: LibraryScale
    /// Where the finger is while it is down.
    @State private var held: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let all = LibraryScale.allCases
            let width = proxy.size.width / CGFloat(all.count)
            let resting = CGFloat(all.firstIndex(of: scale) ?? 0) * width
            let x = held.map { min(max($0 - width / 2, 0), proxy.size.width - width) } ?? resting
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.fill.secondary)
                    .frame(width: width)
                    .scaleEffect(held == nil ? 1 : 1.08)
                    .offset(x: x)
                    .animation(.snappy(duration: 0.28, extraBounce: 0.08), value: x)
                    .animation(.snappy(duration: 0.2), value: held == nil)
                HStack(spacing: 0) {
                    ForEach(all) { option in
                        Text(option.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityAddTraits(option == scale ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { scale = option }
                    }
                }
            }
            .contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { held = $0.location.x }
                .onEnded { value in
                    held = nil
                    scale = all[min(max(Int(value.location.x / width), 0), all.count - 1)]
                })
        }
        .padding(4)
        .sensoryFeedback(.selection, trigger: scale)
    }
}
