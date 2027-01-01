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
    let reveal: (String) -> Void

    @State private var months: [DateGroup] = []
    @State private var years: [DateGroup] = []
    @State private var monthsShown = 0.0
    @State private var yearsShown = 0.0
    /// Solid while Years or Months is up, so the grid never shows through a change between them.
    @State private var backdrop = 0.0
    /// How large each view is on its way in or out.
    @State private var sizes: [LibraryScale: CGFloat] = [:]
    @State private var mounted: Set<LibraryScale> = []
    /// The card tapped, which decides where to go.
    @State private var tapped: DateGroup?
    /// The group each view was opened on.
    @State private var focus: [LibraryScale: Int] = [:]
    @State private var entered: Int?
    @State private var run = 0
    @State private var cards = Cards()

    private final class Cards { var frames: [LibraryScale: [Int: CGRect]] = [:] }

    static let animation = Animation.smooth(duration: 0.3)

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea().opacity(backdrop)
            if mounted.contains(.months) {
                layer(.months).opacity(monthsShown)
            }
            if mounted.contains(.years) {
                layer(.years).opacity(yearsShown)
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
            .scaleEffect(sizes[which] ?? 1)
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

    /// A short cross-fade with a slight zoom: in when going from years towards photos, out on the way back.
    private func move(from old: LibraryScale, to new: LibraryScale) async {
        run += 1
        let this = run
        let chosen = tapped
        tapped = nil
        if old == .all { group() }

        // The card being left, and the one on the other side to be at.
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

        let deeper = LibraryScale.allCases.firstIndex(of: new)! > LibraryScale.allCases.firstIndex(of: old)!
        if new != .all {
            focus[new] = target?.id
            mounted.insert(new)
            sizes[new] = deeper ? 0.94 : 1.06
        } else if let source, chosen != nil || source.id != entered {
            reveal(source.firstID)
        }
        if old == .all { entered = target?.id }
        // Let the new side be laid out and scrolled to its place first.
        try? await Task.sleep(for: .milliseconds(new == .all ? 90 : 40))
        guard this == run else { return }

        withAnimation(Self.animation) {
            if new != .all { sizes[new] = 1 }
            if old != .all { sizes[old] = deeper ? 1.06 : 0.94 }
            monthsShown = new == .months ? 1 : 0
            yearsShown = new == .years ? 1 : 0
            backdrop = new == .all ? 0 : 1
        } completion: {
            guard this == run else { return }
            mounted = new == .all ? [] : [new]
            if new == .all { cards.frames = [:] }
        }
    }
}
