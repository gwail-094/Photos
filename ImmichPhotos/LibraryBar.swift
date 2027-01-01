import SwiftUI

/// How the library is laid out: by year, by month, or every photo.
enum LibraryScale: String, CaseIterable, Identifiable {
    case years = "Years", months = "Months", all = "All"
    var id: Self { self }
}

/// What the library tells the tab bar about itself.
@MainActor @Observable
final class LibraryBarState {
    /// Scrolled back into older photos, so Years, Months and All are showing.
    var folded = false
    var scale = LibraryScale.all
    var selecting = false
    /// Counts presses of Library while it is already showing.
    var bottomRequests = 0
}

/// The tab bar's accessory. The system puts it between the folded tabs and Search.
struct ScaleAccessory: View {
    @Bindable var state: LibraryBarState
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        ScalePicker(scale: $state.scale)
            // Tapping the folded button opens the tabs again, and this goes away with it.
            .onChange(of: placement) { old, new in
                if old == .inline && new == .expanded && state.scale == .all { state.folded = false }
            }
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
