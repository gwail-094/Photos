import SwiftUI

struct LibraryView: View {
    let store: LibraryStore
    let client: ImmichClient

    @Environment(Session.self) private var session
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("gridColumns") private var columnCount = 3
    @AppStorage("aspectGrid") private var aspectGrid = false
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var topDate: Date?
    @State private var opened: Opened?
    // Set by the long-press menu.
    @State private var shared: SharedFile?
    @State private var hiding: LibraryItem?
    @State private var trashing: LibraryItem?
    @State private var albumFor: LibraryItem?
    @State private var albumName = ""
    @State private var dating: LibraryItem?
    @State private var locating: LibraryItem?
    @State private var actionError: String?
    /// Where each thumbnail is on screen, for the viewer to fly from and back to.
    @State private var frames = Frames()
    @State private var lifted: String?

    // Where the grid is, for the header and for drag selection.
    @State private var position = ScrollPosition()
    @State private var scrolled: CGFloat = 0
    @State private var atEnd = true
    @State private var gridFrame = CGRect.zero
    @State private var drag: Drag?
    /// Until the grid is scrolled by hand it follows the newest photo.
    @State private var touched = false
    @State private var autoScroll: Task<Void, Never>?

    private let steps = [1, 3, 5, 7]

    private struct Opened: Identifiable { let id: String }
    private final class Frames { var byID: [String: CGRect] = [:] }

    private struct Drag {
        let anchor: Int
        let before: Set<String>
        /// Starting on a selected photo deselects the ones dragged over.
        let removing: Bool
        var finger: CGPoint
    }

    private struct Edge: Equatable {
        let offset: CGFloat
        let atEnd: Bool
    }

    /// Blank cells up front keep the newest row full, as in Photos.
    private var blanks: Int { (columnCount - store.shown.count % columnCount) % columnCount }

    /// Changes whenever the grid should start over.
    private var layout: String {
        let filters = store.categories.map(\.rawValue).sorted().joined(separator: ",")
        return "\(store.source)-\(filters)-\(store.sort)-\(columnCount)"
    }

    var body: some View {
        let shown = store.shown
        let overPhotos = scrolled > 8 && !shown.isEmpty
        GeometryReader { proxy in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columnCount), spacing: 2) {
                    ForEach(0..<blanks, id: \.self) { _ in
                        Color.clear.aspectRatio(1, contentMode: .fit)
                    }
                    ForEach(shown) { item in
                        cell(item, pixels: proxy.size.width / CGFloat(columnCount) * displayScale)
                    }
                }
                .scrollTargetLayout()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gridFrame = $0 }
                .gesture(HoldAndDrag(isEnabled: selecting, changed: dragged, ended: endDrag))
            }
            .scrollPosition($position)
            // Open at the newest photo, but keep a short list at the top.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { touched = true }
            }
            // Immich photos arrive after the first draw; stay with the newest as they do.
            .task(id: store.shown.count) {
                guard !touched else { return }
                try? await Task.sleep(for: .milliseconds(50))
                position.scrollTo(edge: .bottom)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollGeometryChange(for: Edge.self) { geometry in
                Edge(offset: geometry.contentOffset.y + geometry.contentInsets.top,
                     atEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - 40)
            } action: { _, edge in
                scrolled = edge.offset
                atEnd = edge.atEnd
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                let visible = Set(ids)
                topDate = store.shown.first { visible.contains($0.id) }?.date
            }
            // A new filter, order or zoom level starts at the newest photo again.
            .id(layout)
        }
        .onChange(of: layout) {
            touched = false
            position = ScrollPosition()
        }
        .sheet(item: $shared) { ShareSheet(url: $0.url) }
        .sheet(item: $dating) { item in
            DateSheet(date: item.date) { date in act { try await store.setDate(date, of: item) } }
        }
        .sheet(item: $locating) { item in
            LocationSheet(item: item) { place in act { try await store.setLocation(place, of: item) } }
        }
        .confirmationDialog(
            "This photo is only on Immich.", isPresented: present($hiding), titleVisibility: .visible, presenting: hiding
        ) { item in
            Button("Move to Immich Archive", role: .destructive) {
                act { try await store.hide(item) }
            }
        }
        .confirmationDialog("", isPresented: present($trashing), titleVisibility: .hidden, presenting: trashing) { item in
            Button(item.isVideo ? "Delete Video" : "Delete Photo", role: .destructive) {
                act { try await store.delete(item) }
            }
        } message: { item in
            Text("This \(item.isVideo ? "video" : "photo") will be deleted from the library. It will be in Recently Deleted.")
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
        .fullScreenCover(item: $opened) { opened in
            PhotoViewer(store: store, client: client, start: opened.id) { id in
                frames.byID[id]
            } onShowing: { id in
                lifted = id
                // One that is off screen is scrolled to, so there is somewhere to fly back to.
                if frames.byID[id].map(gridFrame.intersects) != true { position.scrollTo(id: id, anchor: .center) }
            } onClose: {
                withoutAnimation {
                    self.opened = nil
                }
            } onLanded: { id in
                // Another photo may have been opened in the meantime.
                if lifted == id { lifted = nil }
            }
            .presentationBackground(.clear)
        }
        .safeAreaBar(edge: .top) {
            header(overPhotos: overPhotos)
                .environment(\.colorScheme, overPhotos ? .dark : colorScheme)
                .background {
                    LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.3), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -24)
                        .ignoresSafeArea()
                        .opacity(overPhotos ? 1 : 0)
                        .allowsHitTesting(false)
                }
        }
        // Keeps the status bar readable over the darkened top edge.
        .toolbarColorScheme(overPhotos ? .dark : colorScheme, for: .navigationBar)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .overlay { if shown.isEmpty { emptyState } }
        .simultaneousGesture(MagnifyGesture().onEnded { value in
            if value.magnification > 1.2 { zoomGrid(-1) }
            if value.magnification < 0.8 { zoomGrid(1) }
        })
    }

    private func zoomGrid(_ step: Int) {
        let index = steps.firstIndex(of: columnCount) ?? 1
        columnCount = steps[min(max(index + step, 0), steps.count - 1)]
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
                    let width = min(360, 440 * item.aspect)
                    Thumbnail(item: item, client: client, pixels: 1200, aspect: item.aspect)
                        .frame(width: width, height: width / item.aspect)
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
                guard selecting else { withoutAnimation { opened = Opened(id: item.id) }; return }
                if selected.remove(item.id) == nil { selected.insert(item.id) }
            }
            // Its picture is in the viewer while this is open.
            .opacity(lifted == item.id ? 0 : 1)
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

    /// The viewer animates itself, so the system's cover animation is switched off.
    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    // MARK: Long-press menu

    @ViewBuilder private func menu(for item: LibraryItem) -> some View {
        ControlGroup {
            Button("Copy", systemImage: "doc.on.doc") { act { try await store.copy(item) } }
            Button("Duplicate", systemImage: "plus.square.on.square") { act { try await store.duplicate(item) } }
                .disabled(!item.isOnDevice)
            Button("Hide", systemImage: "eye.slash") {
                // iOS shows its own confirmation for iPhone photos.
                if item.isOnDevice { act { try await store.hide(item) } } else { hiding = item }
            }
        }
        Section {
            Button("Share", systemImage: "square.and.arrow.up") {
                act { shared = SharedFile(url: try await PhotoDetails.exportFile(of: item, client: client)) }
            }
            Button(item.isFavorite ? "Unfavorite" : "Favorite",
                   systemImage: item.isFavorite ? "heart.slash" : "heart") {
                act { try await store.toggleFavorite(item) }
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
        let count = store.shown.count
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
                        removing: selected.contains(store.shown[start].id), finger: point)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            startAutoScroll()
        }
        drag?.finger = point
        updateSelection()
    }

    private func updateSelection() {
        guard let drag, let end = index(at: drag.finger) else { return }
        let range = store.shown[min(drag.anchor, end)...max(drag.anchor, end)].map(\.id)
        selected = drag.removing ? drag.before.subtracting(range) : drag.before.union(range)
    }

    /// Scrolls while the finger rests near the top or bottom.
    private func startAutoScroll() {
        autoScroll?.cancel()
        autoScroll = Task {
            let height = UIScreen.main.bounds.height
            while !Task.isCancelled, let finger = drag?.finger {
                let speed = finger.y < 190 ? (finger.y - 190) / 8 : max(finger.y - (height - 150), 0) / 8
                if speed != 0 {
                    position.scrollTo(y: max(scrolled + speed, 0))
                    updateSelection()
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func endDrag() {
        autoScroll?.cancel()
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
                    if selecting {
                        Text("\(selected.count) selected")
                    } else if atEnd || topDate == nil {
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
            FilterMenu(store: store, columnCount: $columnCount, aspectGrid: $aspectGrid,
                       steps: steps, zoom: zoomGrid, signOut: session.logOut)
            Button {
                selecting.toggle()
                selected = []
                endDrag()
            } label: {
                Text(selecting ? "Cancel" : "Select").frame(height: 30).padding(.horizontal, 4)
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal)
    }

    @ViewBuilder private var emptyState: some View {
        if !store.isLoading && !store.isFiltering {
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
