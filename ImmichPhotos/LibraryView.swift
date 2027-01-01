import SwiftUI

/// A set of photos shown in the library's grid in place of the library, such as search results.
struct GridResults {
    /// Changes whenever the grid should start over.
    let key: String
    let items: () -> [LibraryItem]
    let columns: Int
    let setColumns: (Int) -> Void
    /// Given whether photos are being selected, and which.
    let header: (Binding<Bool>, Binding<Set<String>>) -> AnyView
    /// A large picture that scrolls away above the grid, running under the header.
    var cover: (() -> AnyView)? = nil
    var selectionBar: ((Binding<Bool>, Binding<Set<String>>) -> AnyView)? = nil
    /// Looking at the favorites, where the selected ones can be taken out in one go.
    var unfavorites = false
}

struct LibraryView: View {
    let store: LibraryStore
    let client: ImmichClient
    var results: GridResults?
    /// Only the library itself has its own bar.
    var bar: LibraryBarState? = nil
    /// Leaves for another tab from that bar.
    var leave: ((_ search: Bool) -> Void)? = nil

    private var scale: LibraryScale { bar?.scale ?? .all }
    @State private var scrolling = false
    /// Handing over to the system's bar on the way to Search.
    @State private var handingOver = false

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("gridColumns") private var libraryColumns = 3
    @AppStorage("aspectGrid") private var aspectGrid = false
    @State private var selecting = false
    /// Follows `selecting` once the tab bar has left, so the two bars never show together.
    @State private var selectionBarShown = false
    @State private var linking: LinkTarget?
    @State private var selected = Set<String>()
    @State private var topDate: Date?
    @State private var exporter = Exporter()
    // Set by the long-press menu.
    @State private var hiding: LibraryItem?
    @State private var trashing: LibraryItem?
    @State private var albumFor: LibraryItem?
    @State private var albumName = ""
    @State private var dating: LibraryItem?
    @State private var locating: LibraryItem?
    @State private var actionError: String?
    /// Where each thumbnail is on screen, for the viewer to fly from and back to.
    @State private var frames = Frames()
    @State private var opened: Opened?
    /// The photo that is out of its place in the grid, in the viewer or on its way.
    @State private var lifted = Lifted()

    // Where the grid is, for the header and for drag selection.
    @State private var position = ScrollPosition()
    @State private var scrolled: CGFloat = 0
    @State private var atEnd = true
    @State private var gridFrame = CGRect.zero
    @State private var drag: Drag?
    /// Until the grid is scrolled by hand it follows the newest photo.
    @State private var touched = false

    private let steps = [1, 3, 5, 7]
    @State private var zooming: GridZoom?
    /// Counts the pictures fetched for a pinch, to draw them as they arrive.
    @State private var pinchLoaded = 0
    /// The height between the bars.
    @State private var visibleHeight: CGFloat = 0
    @State private var coverHeight: CGFloat = 0

    private var items: [LibraryItem] { results?.items() ?? store.shown }
    private var columnCount: Int { results?.columns ?? libraryColumns }
    @State private var deleting = false

    private struct Opened: Identifiable { let id: String }
    private final class Frames { var byID: [String: CGRect] = [:] }

    private struct Drag {
        let anchor: Int
        let before: Set<String>
        /// Starting on a selected photo deselects the ones dragged over.
        let removing: Bool
    }

    private struct Edge: Equatable {
        let offset: CGFloat
        let atEnd: Bool
        let height: CGFloat
        /// How far the newest photo is below the screen.
        let below: CGFloat
    }

    /// Blank cells up front keep the newest row full, as in Photos.
    private var blanks: Int { results == nil ? (columnCount - items.count % columnCount) % columnCount : 0 }

    /// Changes whenever the grid should start over.
    private var layout: String {
        if let results { return results.key }
        let filters = store.categories.map(\.rawValue).sorted().joined(separator: ",")
        return "\(store.source)-\(filters)-\(store.sort)"
    }

    var body: some View {
        page
        .sheet(item: $dating) { item in
            DateSheet(date: item.date) { date in act { try await store.setDate(date, of: item) } }
        }
        .sheet(item: $locating) { item in
            LocationSheet(item: item) { place in act { try await store.setLocation(place, of: item) } }
        }
        .alert(
            "This photo is only on Immich.", isPresented: present($hiding), presenting: hiding
        ) { item in
            Button("Cancel", role: .cancel) {}
            Button("Move to Immich Archive", role: .destructive) {
                act { try await store.hide(item) }
            }
        }
        .alert(trashing?.isVideo == true ? "Delete Video?" : "Delete Photo?", isPresented: present($trashing), presenting: trashing) { item in
            Button("Cancel", role: .cancel) {}
            Button(item.isVideo ? "Delete Video" : "Delete Photo", role: .destructive) {
                act { try await store.delete(item) }
            }
        } message: { item in
            Text(store.isTrashed(item)
                 ? "This \(item.isVideo ? "video" : "photo") will be permanently deleted from Immich. This can't be undone."
                 : "This \(item.isVideo ? "video" : "photo") will be deleted from the library. It will be in Recently Deleted.")
        }
        .alert("New Album", isPresented: present($albumFor), presenting: albumFor) { item in
            TextField("Name", text: $albumName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = albumName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { act { try await store.createAlbum(named: name, with: item) } }
            }
        }
        .alert("Something went wrong", isPresented: present($actionError)) {
        } message: {
            Text(actionError ?? "")
        }
    }

    /// The grid with its bars, apart from the sheets over it.
    private var page: some View {
        let shown = items
        let overPhotos = scrolled > 8 && !shown.isEmpty
        return GeometryReader { proxy in
            ScrollView {
                if let cover = results?.cover {
                    VStack(spacing: 2) {
                        cover().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { coverHeight = $0 }
                        grid(shown, width: proxy.size.width)
                    }
                } else {
                    grid(shown, width: proxy.size.width)
                }
            }
            .scrollPosition($position)
            .scrollDisabled(zooming != nil)
            // Open at the newest photo, but keep a short list at the top.
            .defaultScrollAnchor(results == nil ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { touched = true }
                scrolling = phase == .interacting || phase == .decelerating
            }
            // Immich photos arrive after the first draw; stay with the newest as they do.
            .task(id: shown.count) {
                guard !touched, results == nil else { return }
                try? await Task.sleep(for: .milliseconds(50))
                position.scrollTo(edge: .bottom)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollGeometryChange(for: Edge.self) { geometry in
                Edge(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                     atEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - 40,
                     height: geometry.contentSize.height,
                     below: geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { old, edge in
                // A tap on the status bar scrolls up with no scroll phase. The position still
                // holds the last place the app scrolled to and would pull the grid back there.
                let scrolledUp = edge.height == old.height && old.offset > 100 && edge.offset < old.offset - 20
                if scrolledUp && !store.isLoading && zooming == nil && drag == nil && opened == nil
                    && (position.edge != nil || position.point != nil || position.viewID != nil) {
                    touched = true
                    position = ScrollPosition()
                }
                scrolled = edge.offset
                atEnd = edge.atEnd
                // Scrolling into older photos folds the tabs into a button, as in Photos.
                if let bar, scrolling, !bar.folded, edge.below > 60, abs(edge.offset - old.offset) > 1 {
                    withAnimation(Self.folding) { bar.folded = true }
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                // The container already leaves out the bars.
                $0.containerSize.height
            } action: { _, height in visibleHeight = height }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                let visible = Set(ids)
                topDate = items.first { visible.contains($0.id) }?.date
            }
            // A new filter or order starts at the newest photo again.
            .id(layout)
            .gesture(Pinch(began: beginZoom, changed: pinched, ended: endZoom))
            .overlay {
                if let zooming {
                    ZoomStage(columns: zooming.columns, finger: zooming.finger, pivot: zooming.pivot, anchor: zooming.anchor,
                              unit: zooming.unit, items: shown, levels: steps.map(level), left: gridFrame.minX,
                              fit: aspectGrid, symbol: store.syncSymbol(for:), loaded: pinchLoaded)
                }
            }
        }
        .onChange(of: store.reveal, initial: true) { _, id in
            guard results == nil, let id else { return }
            // Any filter could be hiding it.
            store.source = .all
            store.categories = []
            store.showScreenshots = true
            bar?.scale = .all
            selecting = false
            selected = []
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                touched = true
                position.scrollTo(id: id, anchor: .center)
                // The pictures around it need a moment to load.
                try? await Task.sleep(for: .milliseconds(450))
                position = ScrollPosition()
                store.reveal = nil
                Dissolve.finish()
                // Once whatever was on top has faded away.
                try? await Task.sleep(for: .milliseconds(300))
                store.nudged = id
                try? await Task.sleep(for: .milliseconds(1200))
                if store.nudged == id { store.nudged = nil }
            }
        }
        .onChange(of: bar?.bottomRequests ?? 0, toNewest)
        .onChange(of: layout) {
            touched = false
            position = ScrollPosition()
        }
        .fullScreenCover(item: $opened) { opened in
            PhotoViewer(store: store, client: client, start: opened.id, source: results?.items) { id in
                lifted.id = id
                // One that is off screen is scrolled to, so there is somewhere to zoom back to.
                if frames.byID[id].map(gridFrame.intersects) != true { position.scrollTo(id: id, anchor: .center) }
            } onClose: {
                position = ScrollPosition()
                instantly { self.opened = nil }
            } cellFrame: { id in
                frames.byID[id].flatMap { gridFrame.intersects($0) && UIScreen.main.bounds.intersects($0) ? $0 : nil }
            } onLanded: {
                lifted.id = nil
            }
        }
        // The cover reaches the top of the screen.
        .ignoresSafeArea(edges: results?.cover == nil ? [] : .top)
        .safeAreaBar(edge: .top) {
            Group {
                if let results { results.header($selecting, $selected) } else { header(overPhotos: overPhotos) }
            }
                .opacity(scale == .all ? 1 : 0)
                .allowsHitTesting(scale == .all)
                .animation(DateScales.animation, value: scale)
                .environment(\.colorScheme, overPhotos ? .dark : colorScheme)
                .background {
                    LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.3), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -24)
                        .ignoresSafeArea()
                        .opacity(overPhotos && scale == .all ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
        // Keeps the status bar readable over the darkened top edge.
        .toolbarColorScheme(overPhotos && scale == .all ? .dark : colorScheme, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .overlay { if shown.isEmpty { emptyState } }
        .overlay {
            if let bar {
                @Bindable var bar = bar
                DateScales(scale: $bar.scale, items: shown, client: client,
                           gridDate: { atEnd ? nil : topDate },
                           reveal: reveal)
            }
        }
        .safeAreaBar(edge: .bottom) {
            if selecting {
                if selectionBarShown {
                    if let bar = results?.selectionBar { bar($selecting, $selected) } else { selectionBar }
                }
            } else if let bar, let leave {
                @Bindable var bar = bar
                LibraryBar(collapsed: bar.folded, scale: $bar.scale, newest: { bar.bottomRequests += 1 }) {
                    // Years and Months only exist while folded.
                    bar.scale = .all
                    // A scroll still coasting under Years or Months mustn't fold them straight back.
                    scrolling = false
                    withAnimation(Self.folding) { bar.folded = false }
                } collections: {
                    leave(false)
                } search: {
                    // Search only opens as it should with the system's bar there to open from.
                    handingOver = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        leave(true)
                    }
                }
                .opacity(handingOver ? 0 : 1)
                // Sits as low as the system's bar does.
                .padding(.bottom, -13)
            }
        }
        // Back from Search, which leaves the system's bar showing until now.
        .onAppear { handingOver = false }
        // The library draws its own bar, and a selection has one of its own.
        .toolbarVisibility(selecting || (bar != nil && !handingOver) ? .hidden : .automatic, for: .tabBar)
        .onChange(of: selecting) {
            bar?.selecting = selecting
            guard selecting else { return selectionBarShown = false }
            // The library's own bar swaps at once. Elsewhere the system's tab bar has to leave first.
            guard bar == nil else { return selectionBarShown = true }
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                selectionBarShown = selecting
            }
        }
        .sharing(exporter)
        .sharedLink($linking, client: client)
    }

    /// Pressing Library again goes to the newest photo.
    private func toNewest() {
        guard bar != nil, zooming == nil, drag == nil else { return }
        bar?.scale = .all
        bar?.folded = false
        touched = false
        // Let go of the last place, or asking for the same edge again does nothing.
        position = ScrollPosition()
        Task {
            withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .bottom) }
        }
    }

    private static let folding = Animation.bouncy(duration: 0.45, extraBounce: 0.04)

    /// Puts a photo's row at the top, or as near as the end of the grid allows. Worked out here
    /// because scrolling to an item can run past the end.
    private func reveal(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let grid = level(columnCount)
        let offset = min(grid.point(of: index, unit: .zero).y, max(grid.height - visibleHeight, 0))
        touched = true
        position.scrollTo(y: offset)
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            position = ScrollPosition()
        }
    }

    private func grid(_ shown: [LibraryItem], width: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columnCount), spacing: 2) {
            ForEach(0..<blanks, id: \.self) { _ in
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
            ForEach(shown) { item in
                cell(item, pixels: width / CGFloat(columnCount) * displayScale)
                    // Out here, so the wiggling photo is drawn over all its neighbours.
                    .zIndex(store.nudged == item.id ? 1 : 0)
            }
        }
        .scrollTargetLayout()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gridFrame = $0 }
        .gesture(HoldAndDrag(isEnabled: selecting, changed: dragged, ended: endDrag))
    }

    // MARK: Zooming

    private func level(_ columns: Int) -> GridLevel {
        let count = items.count
        return GridLevel(columns: columns, count: count, width: gridFrame.width,
                         blanks: results == nil ? (columns - count % columns) % columns : 0)
    }

    private func beginZoom(at point: CGPoint) {
        guard zooming == nil, drag == nil, gridFrame.width > 0, let index = index(at: point) else { return }
        let now = level(columnCount)
        let corner = now.point(of: index, unit: .zero)
        let unit = CGPoint(x: min(max((point.x - gridFrame.minX - corner.x) / now.side, 0), 1),
                           y: min(max((point.y - gridFrame.minY - corner.y) / now.side, 0), 1))
        let held = now.point(of: index, unit: unit)
        zooming = GridZoom(columns: CGFloat(columnCount),
                           finger: gridFrame.minY + held.y,
                           pivot: min(max(point.x - gridFrame.minX, 0), gridFrame.width),
                           from: columnCount, anchor: index, unit: unit)
        loadPictures(around: index)
    }

    private func pinched(scale: CGFloat, to point: CGPoint) {
        guard var zoom = zooming, !zoom.settling else { return }
        var columns = CGFloat(zoom.from) / max(scale, 0.05)
        // Past the last level it gives, and resists.
        let (fewest, most) = (CGFloat(steps[0]), CGFloat(steps[steps.count - 1]))
        if columns < fewest { columns = max(fewest - (fewest - columns) * 0.3, 0.75) }
        if columns > most { columns = min(most + (columns - most) * 0.2, most + 1) }
        zoom.columns = columns
        zoom.finger = point.y
        zooming = zoom
    }

    private func endZoom(scale: CGFloat, speed: CGFloat) {
        guard let zoom = zooming, !zoom.settling else { return }
        // Where the pinch was heading, so that a flick carries on.
        let heading = CGFloat(zoom.from) / max(scale + speed * 0.1, 0.05)
        var target = steps.min { abs(log(CGFloat($0) / heading)) < abs(log(CGFloat($1) / heading)) } ?? zoom.from
        // A small but clear pinch still moves one level.
        if target == zoom.from && abs(log(scale)) > 0.18 {
            target = step(from: zoom.from, by: scale > 1 ? -1 : 1)
        }
        settle(on: target)
    }

    private func step(from columns: Int, by step: Int) -> Int {
        let index = steps.firstIndex(of: columns) ?? 1
        return steps[min(max(index + step, 0), steps.count - 1)]
    }

    /// Animates to a level, then hands over to the real grid at the same place.
    private func settle(on target: Int) {
        guard var zoom = zooming else { return }
        zoom.settling = true
        zooming = zoom
        let final = level(target)
        let held = final.point(of: zoom.anchor, unit: zoom.unit)
        // Content can't be scrolled past either end.
        let restingTop = gridFrame.minY + scrolled
        let offset = min(max(restingTop - (zoom.finger - held.y), 0), max(final.height + (results?.cover == nil ? 0 : coverHeight) - visibleHeight, 0))
        withAnimation(.snappy(duration: 0.28, extraBounce: 0)) {
            zooming?.columns = CGFloat(target)
            zooming?.finger = restingTop - offset + held.y
        } completion: {
            touched = true
            if let results { results.setColumns(target) } else { libraryColumns = target }
            Task {
                // Once for the new rows to be laid out, and again in case they weren't yet.
                for _ in 0..<2 {
                    try? await Task.sleep(for: .milliseconds(40))
                    position.scrollTo(y: offset)
                }
                try? await Task.sleep(for: .milliseconds(60))
                // Let go of the offset, so that it doesn't fight a tap on the status bar.
                position = ScrollPosition()
                zooming = nil
            }
        }
    }

    /// The menu's Zoom In and Out, about the middle of the screen.
    private func zoomGrid(_ direction: Int) {
        let target = step(from: columnCount, by: direction)
        guard target != columnCount, zooming == nil else { return }
        beginZoom(at: CGPoint(x: gridFrame.midX, y: UIScreen.main.bounds.midY))
        if zooming == nil {
            if let results { results.setColumns(target) } else { libraryColumns = target }
            return
        }
        Task { settle(on: target) }
    }

    /// Fetches what the smallest level would show, which the grid may not have loaded.
    private func loadPictures(around index: Int) {
        let reach = steps[steps.count - 1] * 14
        let wanted = items[max(index - reach, 0)..<min(index + reach, items.count)]
            .filter { Thumbnail.cached($0.id) == nil }
        guard !wanted.isEmpty else { return }
        Task {
            await withTaskGroup(of: Void.self) { group in
                var next = wanted.makeIterator()
                for _ in 0..<8 {
                    if let item = next.next() { group.addTask { _ = await Thumbnail.load(item, client: client) } }
                }
                while await group.next() != nil {
                    pinchLoaded += 1
                    if let item = next.next() { group.addTask { _ = await Thumbnail.load(item, client: client) } }
                }
            }
        }
    }

    private var chosen: [LibraryItem] { items.filter { selected.contains($0.id) } }

    private var selectionBar: some View {
        let many = chosen
        return HStack {
            Button { exporter.share(many, client: client) } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Share")
            .disabled(many.isEmpty)
            Spacer()
            if results?.unfavorites == true {
                Button { unfavorite(many) } label: {
                    Text(many.isEmpty ? "Select Items" : "Unfavorite (\(many.count))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .frame(height: 30)
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.glass)
                .disabled(many.isEmpty)
            } else {
                ShowSelectedButton(client: client, items: many, selected: $selected)
            }
            Spacer()
            Button {
                // iOS asks for the iPhone's photos itself.
                if many.allSatisfy(\.isOnDevice) { deleteChosen() } else { deleting = true }
            } label: {
                Image(systemName: "trash").frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Delete")
            .disabled(many.isEmpty)
            .alert("Delete \(many.count) Item\(many.count == 1 ? "" : "s")?", isPresented: $deleting) {
                Button("Cancel", role: .cancel) {}
                Button("Delete \(many.count) Item\(many.count == 1 ? "" : "s")", role: .destructive) { deleteChosen() }
            } message: {
                Text(many.contains(where: store.isTrashed)
                     ? "\(many.count == 1 ? "This item" : "These items") will be permanently deleted from Immich. This can't be undone."
                     : "\(many.count == 1 ? "This item" : "These items") will be deleted from the library. "
                        + "\(many.count == 1 ? "It" : "They") will be in Recently Deleted.")
            }
        }
        .padding(.horizontal)
    }

    private func unfavorite(_ items: [LibraryItem]) {
        Task {
            do {
                try await store.unfavorite(items)
                selecting = false
                selected = []
            } catch {
                // Tapping "Don't Allow" on the system sheet isn't a failure.
                if (error as NSError).code != 3072 { exporter.message = error.localizedDescription }
            }
        }
    }

    private func deleteChosen() {
        let many = chosen
        act {
            try await store.delete(many)
            selecting = false
            selected = []
        }
    }

    @ViewBuilder private func cell(_ item: LibraryItem, pixels: CGFloat) -> some View {
        // Holding selects while in select mode, so the menu is only there outside it.
        if selecting {
            thumbnail(item, pixels: pixels)
        } else {
            thumbnail(item, pixels: pixels)
                .contextMenu {
                    menu(for: item)
                } preview: {
                    ItemPreview(item: item, client: client, tallest: 330) {
                        instantly { opened = Opened(id: item.id) }
                    }
                }
        }
    }

    private func thumbnail(_ item: LibraryItem, pixels: CGFloat) -> some View {
        Thumbnail(item: item, client: client, pixels: pixels, fit: aspectGrid)
            .overlay {
                if selecting && selected.contains(item.id) { Color.white.opacity(0.25) }
            }
            // A shadow rising from the bottom edge, under the icon and the video length.
            .overlay(alignment: .bottom) {
                if item.isVideo || store.syncSymbol(for: item) != nil {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black.opacity(0.12), location: 0.45),
                                           .init(color: .black.opacity(0.5), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: columnCount > 3 ? 28 : 48)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if selecting && selected.contains(item.id) {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .blue)
                        .font(.title3)
                        .padding(6)
                } else if let symbol = store.syncSymbol(for: item) {
                    syncBadge(symbol)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.isVideo {
                    Text(Duration.seconds(item.seconds).formatted(.time(pattern: .minuteSecond)))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        // In the aspect ratio grid the corner can be blank, so add a backing.
                        .padding(.horizontal, aspectGrid ? 5 : 0)
                        .background(.black.opacity(aspectGrid ? 0.5 : 0), in: .capsule)
                        .padding(6)
                }
            }
            .onTapGesture {
                // Lifting the fingers after a pinch can count as a tap.
                guard zooming == nil else { return }
                guard selecting else {
                    instantly { opened = Opened(id: item.id) }
                    return
                }
                if selected.remove(item.id) == nil { selected.insert(item.id) }
            }
            // Its picture is in the viewer while that is open.
            .modifier(HiddenWhileLifted(lifted: lifted, id: item.id))
            .modifier(Nudge(store: store, id: item.id))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.byID[item.id] = $0 }
            .onDisappear { frames.byID[item.id] = nil }
    }

    /// A white icon. The fade under it keeps it readable on any photo.
    private func syncBadge(_ symbol: String) -> some View {
        // Smaller in the denser grids, where a full-size icon would cover the photo.
        let small = columnCount > 3
        return Image(systemName: symbol)
            .font(.system(size: small ? 9 : 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(small ? 3 : 6)
            .allowsHitTesting(false)
            .accessibilityLabel(Self.syncLabels[symbol] ?? "")
    }

    private static let syncLabels = [
        "checkmark.icloud.fill": "Only on Immich",
        "externaldrive.fill": "On Immich and this iPhone",
        "icloud.dashed": "Not on Immich yet",
        "xmark.icloud.fill": "Immich couldn't be checked",
    ]

    // MARK: Long-press menu

    @ViewBuilder private func menu(for item: LibraryItem) -> some View {
        ControlGroup {
            Button("Copy", systemImage: "doc.on.doc") { act { try await store.copy(item) } }
            Button("Duplicate", systemImage: "plus.square.on.square") { act { try await store.duplicate(item) } }
                .disabled(!item.isOnDevice)
            if store.isTrashed(item) {
                Button("Recover", systemImage: "arrow.uturn.backward") { act { try await store.recover([item]) } }
            } else if store.isArchived(item) {
                Button("Unhide", systemImage: "eye") { act { try await store.unhide([item]) } }
            } else {
                Button("Hide", systemImage: "eye.slash") {
                    // iOS shows its own confirmation for iPhone photos.
                    if item.isOnDevice { act { try await store.hide(item) } } else { hiding = item }
                }
            }
        }
        Section {
            Button("Share", systemImage: "square.and.arrow.up") {
                exporter.share([item], client: client)
            }
            Button(item.isFavorite ? "Unfavorite" : "Favorite",
                   systemImage: item.isFavorite ? "heart.slash" : "heart") {
                act { try await store.toggleFavorite(item) }
            }
            if let id = item.immichID, !store.isTrashed(item) {
                Button("Create Link", systemImage: "link") { linking = LinkTarget(assets: [id]) }
            }
        }
        Section {
            Menu("Add To", systemImage: "rectangle.stack.badge.plus") {
                Button("New Album…", systemImage: "plus") {
                    albumName = ""
                    albumFor = item
                }
                ForEach(item.isOnDevice ? store.deviceAlbums : store.serverAlbums) { album in
                    Button(album.name, systemImage: "rectangle.stack") {
                        act {
                            if case .server(let id) = item.source {
                                try await client.add(id: id, toAlbum: album.id)
                            } else {
                                try await store.add(item, toDeviceAlbum: album.id)
                            }
                        }
                    }
                }
            }
            Menu("Adjust Info", systemImage: "info.circle") {
                Button("Adjust Date & Time", systemImage: "calendar") { dating = item }
                Button("Adjust Location", systemImage: "mappin.and.ellipse") { locating = item }
            }
        }
        Section {
            Button("Delete", systemImage: "trash", role: .destructive) {
                // iOS shows its own confirmation for iPhone photos.
                if item.isOnDevice { act { try await store.delete(item) } } else { trashing = item }
            }
        }
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch {
                // Tapping "Don't Allow" on a system sheet isn't a failure.
                if (error as NSError).code != 3072 { actionError = error.localizedDescription }
            }
        }
    }

    private func present<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: Drag selection

    /// The photo under a point on screen, counting from the first one.
    private func index(at point: CGPoint) -> Int? {
        let count = items.count
        guard count > 0, gridFrame.width > 0 else { return nil }
        let side = (gridFrame.width + 2) / CGFloat(columnCount)
        let column = min(max(Int((point.x - gridFrame.minX) / side), 0), columnCount - 1)
        let row = max(Int((point.y - gridFrame.minY) / side), 0)
        return min(max(row * columnCount + column - blanks, 0), count - 1)
    }

    private func dragged(to point: CGPoint) {
        if drag == nil {
            guard let start = index(at: point) else { return }
            drag = Drag(anchor: start, before: selected,
                        removing: selected.contains(items[start].id))
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            // Let go of wherever the grid was last sent, and of following the newest photo.
            touched = true
            position = ScrollPosition()
        }
        guard let drag, let end = index(at: point) else { return }
        let range = items[min(drag.anchor, end)...max(drag.anchor, end)].map(\.id)
        selected = drag.removing ? drag.before.subtracting(range) : drag.before.union(range)
    }

    private func endDrag() {
        drag = nil
    }

    // MARK: Header

    private var countLabel: String {
        let count = store.shown.count
        let videos = store.shown.count(where: \.isVideo)
        let noun = videos == 0 ? "Photo" : videos == count ? "Video" : "Item"
        return "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }

    private func header(overPhotos: Bool) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Library").font(.largeTitle.bold())
                Group {
                    if atEnd || topDate == nil {
                        Text(countLabel)
                    } else if let topDate {
                        Text(topDate, format: .dateTime.day().month(.abbreviated).year())
                    }
                }
                .font(.subheadline.weight(.semibold))
                if let error = store.serverError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            .foregroundStyle(overPhotos ? .white : .primary)
            Spacer()
            if store.isLoading || store.isFiltering { ProgressView().padding(.top, 12) }
            if selecting {
                // Filter and ••• share one capsule, with Close beside it.
                HStack(spacing: 4) {
                    filterMenu(joined: true)
                    SelectionMenu(store: store, client: client, exporter: exporter, items: chosen, done: endSelecting)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
                Button(action: endSelecting) { Image(systemName: "xmark").frame(width: 30, height: 30) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Cancel")
            } else {
                filterMenu(joined: false)
                Button {
                    selecting = true
                    selected = []
                } label: {
                    Text("Select").frame(height: 30).padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.horizontal)
    }

    private func filterMenu(joined: Bool) -> some View {
        @Bindable var store = store
        return FilterMenu(categories: $store.categories, sort: $store.sort, source: $store.source,
                          screenshots: $store.showScreenshots, columnCount: $libraryColumns, aspectGrid: $aspectGrid,
                          steps: steps, zoom: zoomGrid,
                          joined: joined)
    }

    private func endSelecting() {
        selecting = false
        selected = []
        endDrag()
    }

    @ViewBuilder private var emptyState: some View {
        if !store.isLoading && !store.isFiltering && results == nil {
            ContentUnavailableView(
                "No Photos",
                systemImage: "photo.on.rectangle",
                description: Text(store.deviceAccessDenied
                    ? "Allow photo access in Settings to see the photos on this iPhone."
                    : "Nothing to show for this filter.")
            )
        }
    }
}
