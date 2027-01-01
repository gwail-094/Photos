import SwiftUI

/// How far the pager is between photos, in photos. Nil while it rests.
/// Kept apart from the viewer so that a swipe only redraws the strip.
@Observable @MainActor
final class PagerPosition {
    var value: Double?
}

/// The thumbnails under a photo, as in Photos. The open one is wider and set apart, following the
/// swipe between photos; dragging the strip closes it up and flips through the photos.
struct FilmStrip: View {
    let items: [LibraryItem]
    let client: ImmichClient
    let current: String
    let pager: PagerPosition
    let select: (String) -> Void
    /// Told while the strip is being flipped through, so the page above can stay light.
    let scrubbed: (Bool) -> Void

    @State private var haptics = UISelectionFeedbackGenerator()
    /// Which photo is in the middle, counted from the first.
    @State private var position: Double
    /// 1 while the open photo stands apart, 0 while the strip is being dragged.
    @State private var open = 1.0
    @State private var scrubbing = false
    @State private var scroll = ScrollPosition()

    private static let width = 20.0, height = 30.0, pitch = 22.0
    /// The room the open photo takes on top of a normal one: itself wider, and a gap on each side.
    private static let extra = 32.0

    init(items: [LibraryItem], client: ImmichClient, current: String, pager: PagerPosition,
         select: @escaping (String) -> Void, scrubbed: @escaping (Bool) -> Void) {
        self.items = items
        self.client = client
        self.current = current
        self.pager = pager
        self.select = select
        self.scrubbed = scrubbed
        _position = State(initialValue: Double(items.firstIndex { $0.id == current } ?? 0))
    }

    private var index: Int { items.firstIndex { $0.id == current } ?? 0 }

    var body: some View {
        GeometryReader { proxy in
            // Well past both edges, so that pictures are in before they are scrolled to.
            let reach = Int(proxy.size.width / Self.pitch / 2) + 16
            let middle = Int(position.rounded())
            let low = max(min(middle - reach, items.count - 1), 0)
            let high = max(min(middle + reach, items.count - 1), low)
            ZStack {
                ForEach(slots(low, high)) { slot in
                    Thumbnail(item: slot.item, client: client, pixels: 120, early: true)
                        .frame(width: Self.width + 10 * open * nearness(slot.number), height: Self.height)
                        .clipShape(.rect(cornerRadius: 4))
                        .offset(x: offset(slot.number))
                }
            }
            .frame(width: proxy.size.width, height: Self.height)
            .allowsHitTesting(false)
            // An empty scroll view gives the drag its momentum.
            .overlay {
                ScrollView(.horizontal) {
                    Color.clear
                        .frame(width: Double(max(items.count - 1, 0)) * Self.pitch + proxy.size.width,
                               height: Self.height)
                        .contentShape(.rect)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(EveryPhoto(pitch: Self.pitch))
                .scrollPosition($scroll)
                .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { _, x in
                    guard scrubbing, !items.isEmpty else { return }
                    position = min(max(x / Self.pitch, 0), Double(items.count - 1))
                    let under = items[Int(position.rounded())].id
                    if under != current {
                        haptics.selectionChanged()
                        select(under)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        haptics.prepare()
                        scrubbed(true)
                        scrubbing = true
                        withAnimation(.easeOut(duration: 0.2)) { open = 0 }
                    } else if phase == .idle && scrubbing {
                        scrubbing = false
                        scrubbed(false)
                        settle()
                    }
                }
                .onTapGesture(coordinateSpace: .named("strip")) { point in
                    let x = point.x - proxy.size.width / 2
                    let nearest = (low...high).min { abs(offset($0) - x) < abs(offset($1) - x) }
                    if let nearest, items.indices.contains(nearest) { select(items[nearest].id) }
                }
            }
            .coordinateSpace(.named("strip"))
        }
        .frame(height: Self.height)
        // Thumbnails dissolve into the edges.
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        // The scroll view can only be moved once it has been laid out.
        .task {
            try? await Task.sleep(for: .milliseconds(50))
            position = Double(index)
            scroll.scrollTo(x: Double(index) * Self.pitch)
        }
        .onChange(of: pager.value) { _, value in
            guard !scrubbing else { return }
            if let value { position = value } else { settle() }
        }
        .onChange(of: current) { if !scrubbing && pager.value == nil { settle() } }
        .onChange(of: items.count) { if !scrubbing { settle() } }
    }

    private struct Slot: Identifiable {
        let number: Int
        let item: LibraryItem
        var id: String { item.id }
    }

    /// Only the thumbnails that can be on screen are made.
    private func slots(_ low: Int, _ high: Int) -> [Slot] {
        guard !items.isEmpty else { return [] }
        return (low...high).map { Slot(number: $0, item: items[$0]) }
    }

    private func settle() {
        withAnimation(.spring(duration: 0.3)) {
            position = Double(index)
            open = 1
        }
        scroll.scrollTo(x: Double(index) * Self.pitch)
    }

    /// 1 for the photo in the middle, falling to 0 at its neighbors.
    private func nearness(_ number: Int) -> Double { max(1 - abs(Double(number) - position), 0) }

    /// Distance of a thumbnail's middle from the middle of the strip.
    private func offset(_ number: Int) -> Double {
        let before = Int(position.rounded(.down))
        let part = position - Double(before)
        let extra = Self.extra * open
        func middle(_ number: Int) -> Double {
            let plain = Double(number) * Self.pitch
            if number < before { return plain }
            if number == before { return plain + extra * (1 - part) / 2 }
            if number == before + 1 { return plain + extra * (1 - part) + extra * part / 2 }
            return plain + extra
        }
        return middle(number) - (middle(before) * (1 - part) + middle(before + 1) * part)
    }
}

/// Lets the strip coast, then stop on a whole photo.
private struct EveryPhoto: ScrollTargetBehavior {
    let pitch: Double

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.x = (target.rect.origin.x / pitch).rounded() * pitch
    }
}
