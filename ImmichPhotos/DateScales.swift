import SwiftUI

/// One month or year of the library.
struct DateGroup: Identifiable, Equatable {
    /// Year times a hundred plus the month, with no month for a year.
    let id: Int
    let date: Date
    /// The photo shown on its card.
    let key: LibraryItem
    /// The first photo of the key photo's day, which is where the grid opens.
    let firstID: String

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.key.id == b.key.id }

    static func months(of items: [LibraryItem]) -> [DateGroup] {
        let calendar = Calendar.current
        let months = Dictionary(grouping: items) { item in
            let parts = calendar.dateComponents([.year, .month], from: item.date)
            return (parts.year ?? 0) * 100 + (parts.month ?? 0)
        }
        return months.keys.sorted().compactMap { id in
            let all = months[id] ?? []
            // A favorite if there is one, otherwise the latest real photo.
            let photos = all.filter { !$0.isVideo && !$0.isScreenshot }.sorted { $0.date < $1.date }
            guard let key = photos.last(where: \.isFavorite) ?? photos.last ?? all.last else { return nil }
            let first = all.first { calendar.isDate($0.date, inSameDayAs: key.date) } ?? key
            return DateGroup(id: id, date: key.date, key: key, firstID: first.id)
        }
    }

    /// A year shows the card of its latest month, so that one can turn into the other.
    static func years(of months: [DateGroup]) -> [DateGroup] {
        Dictionary(grouping: months) { $0.id / 100 }.sorted { $0.key < $1.key }.compactMap { year, months in
            months.last.map { DateGroup(id: year, date: $0.date, key: $0.key, firstID: $0.firstID) }
        }
    }
}

/// The Years and Months views, which lie over the grid and trade pictures with it.
struct DateScales: View {
    @Binding var scale: LibraryScale
    let items: [LibraryItem]
    let client: ImmichClient
    /// The date at the top of the grid, or nil when it is at the newest photo.
    let gridDate: () -> Date?
    /// Where a photo is on screen in the grid, if it is.
    let cell: (String) -> CGRect?
    let reveal: (String) -> Void

    @State private var months: [DateGroup] = []
    @State private var years: [DateGroup] = []
    @State private var monthsShown = 0.0
    @State private var yearsShown = 0.0
    @State private var mounted: Set<LibraryScale> = []
    /// The card tapped, which decides where to go.
    @State private var tapped: DateGroup?
    /// The group each view was opened on.
    @State private var focus: [LibraryScale: Int] = [:]
    @State private var entered: Int?
    @State private var flight: Flying?
    @State private var progress = 0.0
    @State private var run = 0
    /// How far the view coming in still is from its size, when no picture flies to it.
    @State private var pop = 0.0
    @State private var cards = Cards()

    private final class Cards { var frames: [LibraryScale: [Int: CGRect]] = [:] }

    private struct Flying {
        let id: String
        let image: UIImage
        let from: CGRect
        let to: CGRect
        let corners: (CGFloat, CGFloat)
    }

    static let animation = Animation.smooth(duration: 0.42)

    var body: some View {
        ZStack {
            if mounted.contains(.months) {
                layer(.months).scaleEffect(scale == .months ? 1 + pop * 0.08 : 1).opacity(monthsShown)
            }
            if mounted.contains(.years) {
                layer(.years).scaleEffect(scale == .years ? 1 - pop * 0.08 : 1).opacity(yearsShown)
            }
            if let flight {
                FlyingPicture(image: flight.image, from: flight.from, to: flight.to,
                              corners: flight.corners, progress: progress)
            }
        }
        .allowsHitTesting(scale != .all)
        .onChange(of: scale) { old, new in Task { await move(from: old, to: new) } }
        .onChange(of: items.count) { if scale != .all { group() } }
    }

    private func layer(_ which: LibraryScale) -> some View {
        let groups = which == .months ? months : years
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: which == .months ? 28 : 20) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            if which == .months {
                                Text(group.date, format: .dateTime.month(.abbreviated).year())
                                    .font(.title2.bold())
                            }
                            card(group, in: which)
                        }
                        .id(group.id)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 16)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .background(Color(.systemBackground).ignoresSafeArea())
            .onAppear {
                guard let id = focus[which] else { return }
                proxy.scrollTo(id, anchor: .center)
                // Again once the rows around it have their real places.
                Task { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: focus[which]) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private func card(_ group: DateGroup, in which: LibraryScale) -> some View {
        Button {
            tapped = group
            scale = which == .years ? .months : .all
        } label: {
            Thumbnail(item: group.key, client: client, pixels: 1200,
                      aspect: which == .months ? 1.49 : 1.33, early: true)
                .overlay(alignment: .topLeading) {
                    Group {
                        if which == .months {
                            Text(group.date, format: .dateTime.day()).font(.headline)
                        } else {
                            Text(group.date, format: .dateTime.year()).font(.title2.bold())
                        }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 4)
                    .padding(14)
                }
                .clipShape(.rect(cornerRadius: 14))
                // The flying picture stands in for it.
                .opacity(flight?.id == group.key.id ? 0 : 1)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            cards.frames[which, default: [:]][group.id] = $0
        }
        .onDisappear { cards.frames[which]?[group.id] = nil }
    }

    private func group() {
        months = DateGroup.months(of: items)
        years = DateGroup.years(of: months)
    }

    /// The card nearest the middle of the screen.
    private func central(_ which: LibraryScale) -> DateGroup? {
        let middle = UIScreen.main.bounds.midY
        let id = cards.frames[which]?.min { abs($0.value.midY - middle) < abs($1.value.midY - middle) }?.key
        return (which == .months ? months : years).first { $0.id == id }
    }

    private func move(from old: LibraryScale, to new: LibraryScale) async {
        run += 1
        let this = run
        flight = nil
        let chosen = tapped
        tapped = nil
        if old == .all { group() }

        // The card being left, and the one on the other side that it turns into.
        var source: DateGroup?
        var target: DateGroup?
        switch (old, new) {
        case (.all, .months), (.all, .years):
            let date = gridDate() ?? .distantFuture
            let month = months.last { $0.date <= date } ?? months.first
            target = new == .months ? month : years.first { $0.id == (month?.id ?? 0) / 100 } ?? years.last
        case (.months, .years):
            source = chosen ?? central(.months)
            target = years.first { $0.id == (source?.id ?? 0) / 100 }
        case (.years, .months):
            source = chosen ?? central(.years)
            target = months.last { $0.id / 100 == source?.id }
        default:
            source = chosen ?? central(old)
        }

        if new != .all {
            focus[new] = target?.id
            mounted.insert(new)
        } else if let source, chosen != nil || source.id != entered {
            reveal(source.firstID)
        }
        if old == .all { entered = target?.id }
        // Let the new side be laid out, so that there is somewhere to fly to.
        try? await Task.sleep(for: .milliseconds(new == .all ? 90 : 60))
        guard this == run else { return }

        let picture = (source ?? target)?.key
        let from = old == .all ? picture.flatMap { cell($0.id) } : source.flatMap { cards.frames[old]?[$0.id] }
        let to = new == .all ? picture.flatMap { cell($0.id) } : target.flatMap { cards.frames[new]?[$0.id] }
        progress = 0
        pop = 0
        if let picture, let from, let to, let image = Thumbnail.cached(picture.id) {
            flight = Flying(id: picture.id, image: image, from: from, to: to,
                            corners: (old == .all ? 0 : 14, new == .all ? 0 : 14))
            // One frame for it to appear where it starts.
        } else if new != .all {
            pop = 1
        }
        try? await Task.sleep(for: .milliseconds(16))
        guard this == run else { return }
        withAnimation(Self.animation) {
            progress = 1
            pop = 0
            monthsShown = new == .months ? 1 : 0
            yearsShown = new == .years ? 1 : 0
        } completion: {
            guard this == run else { return }
            flight = nil
            mounted = new == .all ? [] : [new]
            if new == .all { cards.frames = [:] }
        }
    }
}

/// A picture on its way between the grid and a card, or between two cards.
private struct FlyingPicture: View, Animatable {
    let image: UIImage
    let from: CGRect
    let to: CGRect
    let corners: (CGFloat, CGFloat)
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * CGFloat(progress) }

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let width = between(from.width, to.width)
            let height = between(from.height, to.height)
            Color.clear
                .frame(width: width, height: height)
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .clipShape(.rect(cornerRadius: between(corners.0, corners.1)))
                .position(x: between(from.midX, to.midX) - origin.x, y: between(from.midY, to.midY) - origin.y)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
