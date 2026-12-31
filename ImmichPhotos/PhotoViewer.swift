import SwiftUI

struct PhotoViewer: View {
    let store: LibraryStore
    let client: ImmichClient
    /// Where an item's thumbnail sits on screen, if it is on screen.
    let cellFrame: (String) -> CGRect?
    /// Tells the grid which photo is out of its place, scrolling to it if needed.
    let onShowing: (String) -> Void
    let onClose: () -> Void

    // The photo travelling between its thumbnail and the screen. Nil while the viewer is at rest.
    @State private var flight: CGRect?
    @State private var flightImage: UIImage?
    @State private var landed = false
    @State private var places: [String: String] = [:]
    @State private var progress = 0.0
    @State private var drag = CGSize.zero
    @State private var dragging: Bool?
    @State private var zoomed = false
    @State private var closing = false
    @State private var screen = CGSize.zero
    @State private var current: String
    @State private var pagerID: String?
    @State private var paging = PagerPosition()
    @State private var swiping = false
    @State private var typing = false
    @State private var editing: LibraryItem?
    @State private var chromeHidden = false
    @State private var showInfo = false
    @State private var infoClosing = false
    @State private var infoVersion = 0
    @State private var slideshow = false
    @State private var confirmHide = false
    @State private var confirmRevert = false
    @State private var namingAlbum = false
    @State private var albumName = ""
    @State private var dating: LibraryItem?
    @State private var locating: LibraryItem?
    @State private var confirmTrash = false
    @Namespace private var glass
    @State private var shared: SharedFile?
    @State private var preparingShare = false
    @State private var error: String?
    @State private var index = 0

    init(store: LibraryStore, client: ImmichClient, start: String, cellFrame: @escaping (String) -> CGRect?,
         onShowing: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.store = store
        self.client = client
        self.cellFrame = cellFrame
        self.onShowing = onShowing
        self.onClose = onClose
        _flight = State(initialValue: cellFrame(start))
        _flightImage = State(initialValue: Thumbnail.cached(start))
        _current = State(initialValue: start)
        _pagerID = State(initialValue: start)
    }

    private var item: LibraryItem? { store.shown.first { $0.id == current } }

    var body: some View {
        let items = store.shown
        pager(items)
            .scrollDisabled(dragging == true)
            .scaleEffect(dragScale)
            .offset(drag)
            .opacity((flight == nil || landed) && !closing ? 1 : 0)
            .animation(nil, value: landed)
            .simultaneousGesture(pullDown)
            .overlay { flightLayer }
            .overlay {
                if showInfo, let item {
                    InfoPanel(item: item, client: client, version: infoVersion, closing: infoClosing,
                              resting: restingFrame(aspect: item.aspect)) {
                        dating = item
                    } adjustLocation: {
                        locating = item
                    } close: {
                        showInfo = false
                        infoClosing = false
                    } failed: {
                        error = $0
                    } typing: {
                        typing = $0
                    } leaving: {
                        infoClosing = true
                    }
                    .id(item.id)
                }
            }
            .ignoresSafeArea()
            .safeAreaInset(edge: .top) {
                if !chromeHidden {
                    topBar.opacity(chromeOpacity).modifier(Away(when: showInfo && !infoClosing))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !chromeHidden && !typing {
                    VStack(spacing: 14) {
                        FilmStrip(items: items, client: client, current: current, pager: paging) { show($0) }
                            .modifier(Away(when: showInfo && !infoClosing))
                        bottomBar
                    }
                    .opacity(chromeOpacity)
                }
            }
            // Fading this, not the whole screen, leaves the grid visible behind the photo.
            .background {
                (chromeHidden ? Color.black : Color(.systemBackground))
                    .opacity(progress * dragFade)
                    .ignoresSafeArea()
            }
            .overlay(alignment: .bottomTrailing) {
                if !chromeHidden && !typing { trash.opacity(chromeOpacity) }
            }
            .overlay {
                if let editing {
                    EditView(item: editing, store: store, client: client) {
                        withAnimation(.easeInOut(duration: 0.25)) { self.editing = nil }
                    }
                    .transition(.opacity)
                }
            }
            .onChange(of: current) { confirmTrash = false }
            .statusBarHidden(chromeHidden || showInfo)
            // A change such as unfavoriting under "Favorites" can remove the open photo.
            .onChange(of: current, initial: true) {
                index = store.shown.firstIndex { $0.id == current } ?? index
            }
            .onChange(of: store.shown.map(\.id)) { _, ids in
                if ids.contains(current) { return }
                if ids.isEmpty { close() } else { show(ids[min(index, ids.count - 1)]) }
            }
            // Look up iPhone places a little ahead, so the title is ready before you get there.
            .task(id: current) {
                let list = store.shown
                guard let at = list.firstIndex(where: { $0.id == current }) else { return }
                for offset in [0, 1, -1, 2, -2] where list.indices.contains(at + offset) {
                    let next = list[at + offset]
                    guard next.isOnDevice, next.city == nil, places[next.id] == nil else { continue }
                    try? await Task.sleep(for: .milliseconds(150))  // Skips photos scrubbed past.
                    if Task.isCancelled { return }
                    if let found = await PhotoDetails.place(of: next, client: client) { places[next.id] = found }
                }
            }
            .sheet(item: $dating) { item in
                DateSheet(date: item.date) { date in
                    perform { _ in
                        try await store.setDate(date, of: item)
                        infoVersion += 1
                    }
                }
            }
            .sheet(item: $locating) { item in
                LocationSheet(item: item) { place in
                    perform { _ in
                        try await store.setLocation(place, of: item)
                        infoVersion += 1
                    }
                }
            }
            .alert("New Album", isPresented: $namingAlbum) {
                TextField("Name", text: $albumName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let name = albumName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { perform { try await store.createAlbum(named: name, with: $0) } }
                }
            }
            .confirmationDialog("Remove all edits from this photo?", isPresented: $confirmRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    // Saving no edits at all is what puts a photo back.
                    perform { try await EditSource.load($0, client: client).save(EditRecipe(), of: $0, store: store, client: client) }
                }
            }
            .confirmationDialog("This photo is only on Immich.", isPresented: $confirmHide, titleVisibility: .visible) {
                Button("Move to Immich Archive", role: .destructive) { perform { try await store.hide($0) } }
            }
            .task(id: slideshow) {
                while slideshow {
                    try? await Task.sleep(for: .seconds(3))
                    let ids = store.shown.map(\.id)
                    guard !Task.isCancelled, slideshow, let at = ids.firstIndex(of: current) else { return }
                    withAnimation(.easeInOut(duration: 0.6)) { pagerID = ids[(at + 1) % ids.count] }
                }
            }
            .sheet(item: $shared) { ShareSheet(url: $0.url) }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(error ?? "")
            }
    }

    // MARK: Opening and closing

    private static let flying = Animation.spring(duration: 0.25, bounce: 0.08)

    private var dragScale: CGFloat { max(1 - max(drag.height, 0) / 900, 0.55) }
    private var dragFade: Double { max(1 - max(drag.height, 0) / 320, 0) }
    private var chromeOpacity: Double { progress * (drag == .zero ? 1 : dragFade) }

    /// Where the photo rests when open, matching how the pager lays it out.
    private func restingFrame(aspect: CGFloat) -> CGRect {
        PhotoLayout.frame(aspect: aspect, screen: screen, chrome: !chromeHidden)
    }

    /// The bare photo. Filling its frame makes a square thumbnail uncrop as the frame grows.
    private var flightLayer: some View {
        GeometryReader { proxy in
            if let flight {
                Color(.secondarySystemBackground)
                    .frame(width: flight.width, height: flight.height)
                    .overlay {
                        if let flightImage { Image(uiImage: flightImage).resizable().scaledToFill() }
                    }
                    .clipShape(.rect(cornerRadius: chromeHidden ? 0 : PhotoLayout.corner * progress))
                    .position(x: flight.midX, y: flight.midY)
            }
            Color.clear
                .onAppear {
                    screen = proxy.size
                    open()
                }
                .onChange(of: proxy.size) { _, size in screen = size }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var aspect: CGFloat {
        if let flightImage { flightImage.size.width / flightImage.size.height } else { item?.aspect ?? 1 }
    }

    private func open() {
        onShowing(current)
        if flightImage == nil, let item {
            Task { flightImage = await Thumbnail.load(item, client: client) }
        }
        Task {
            // Let the photo be drawn on its thumbnail before it sets off.
            try? await Task.sleep(for: .milliseconds(30))
            guard flight != nil else {
                withAnimation(Self.flying) { progress = 1 }
                return
            }
            // Wait for the spring to settle fully, or the last bit jumps.
            withAnimation(Self.flying, completionCriteria: .removed) {
                flight = restingFrame(aspect: aspect)
                progress = 1
            } completion: {
                guard !closing else { return }
                landed = true
                withAnimation(.easeOut(duration: 0.15)) { flight = nil }
            }
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        onShowing(current)  // brings its thumbnail on screen if you swiped far
        flightImage = Thumbnail.cached(current)
        if flightImage == nil, let item {
            Task { flightImage = await Thumbnail.load(item, client: client) }
        }
        // Start from wherever the photo is now, including a drag.
        let rest = restingFrame(aspect: aspect)
        let size = CGSize(width: rest.width * dragScale, height: rest.height * dragScale)
        let center = CGPoint(x: screen.width / 2 + (rest.midX - screen.width / 2) * dragScale + drag.width,
                             y: screen.height / 2 + (rest.midY - screen.height / 2) * dragScale + drag.height)
        flight = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                        width: size.width, height: size.height)
        progress *= dragFade
        drag = .zero
        Task {
            // Give the grid a moment to lay out the cell it scrolled to.
            try? await Task.sleep(for: .milliseconds(40))
            withAnimation(Self.flying, completionCriteria: .removed) {
                progress = 0
                if let target = cellFrame(current) { flight = target } else { flight = nil }
            } completion: {
                onClose()
            }
        }
    }

    /// Pull the photo down to close, as in Photos.
    private var pullDown: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                if dragging == nil {
                    let move = value.translation
                    dragging = !zoomed && !closing && move.height > abs(move.width)
                }
                if dragging == true { drag = value.translation }
            }
            .onEnded { value in
                let wasDragging = dragging == true
                dragging = nil
                guard wasDragging else {
                    // A swipe up opens the details.
                    let move = value.translation
                    if !zoomed && !closing && -move.height > max(abs(move.width), 80) { showInfo = true }
                    return
                }
                if drag.height > 120 || value.predictedEndTranslation.height > 320 {
                    close()
                } else {
                    withAnimation(Self.flying) { drag = .zero }
                }
            }
    }

    /// Photos sit this far apart on each side while swiping between them.
    private static let gutter = 20.0

    private func pager(_ items: [LibraryItem]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    MediaPage(item: item, client: client, isCurrent: item.id == current, chrome: !chromeHidden) {
                        slideshow = false
                        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
                    } onZoom: {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = true }
                    } onZoomed: {
                        zoomed = $0
                    }
                    .id(store.revisions[item.id, default: 0])
                    .padding(.horizontal, Self.gutter)
                    .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $pagerID)
        .onScrollPhaseChange { _, phase in
            swiping = phase != .idle
            if !swiping { paging.value = nil }
        }
        .onScrollGeometryChange(for: Double.self) {
            $0.containerSize.width > 0 ? ($0.contentOffset.x + $0.contentInsets.leading) / $0.containerSize.width : 0
        } action: { _, value in
            if swiping { paging.value = min(max(value, 0), Double(max(items.count - 1, 0))) }
        }
        .onChange(of: pagerID) { _, id in
            guard let id, id != current else { return }
            current = id
            zoomed = false
        }
        .padding(.horizontal, -Self.gutter)
    }

    private func show(_ id: String) {
        current = id
        pagerID = id
        zoomed = false
    }

    private var place: String? { item.flatMap { $0.city ?? places[$0.id] } }

    private var topBar: some View {
        HStack {
            circle("chevron.backward", "Back") { close() }
            Spacer()
            if let item {
                Button { showInfo = true } label: {
                    VStack(spacing: 0) {
                        Text(place ?? day(item.date)).font(.subheadline.weight(.semibold))
                        Text(subtitle(item.date)).font(.caption2)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .frame(height: 44)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive())
            }
            Spacer()
            Menu {
                if let item { moreMenu(item) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(.primary)
            .accessibilityLabel("More")
        }
        .padding(.horizontal)
    }

    @ViewBuilder private func moreMenu(_ item: LibraryItem) -> some View {
        ControlGroup {
            Button("Copy", systemImage: "doc.on.doc") { perform { try await store.copy($0) } }
            Button("Duplicate", systemImage: "plus.square.on.square") { perform { try await store.duplicate($0) } }
                .disabled(!item.isOnDevice)
            Button("Hide", systemImage: "eye.slash") {
                // iOS shows its own confirmation for iPhone photos.
                if item.isOnDevice { perform { try await store.hide($0) } } else { confirmHide = true }
            }
        }
        Section {
            Button("Start Slideshow", systemImage: "play.rectangle") {
                withAnimation { chromeHidden = true }
                slideshow = true
            }
        }
        if item.isEdited && !item.isVideo {
            Section {
                Button("Revert to Original", systemImage: "arrow.counterclockwise") { confirmRevert = true }
            }
        }
        Section {
            Menu("Add To", systemImage: "photo.stack") {
                Menu("Album", systemImage: "rectangle.stack") {
                    ForEach(item.isOnDevice ? store.deviceAlbums : store.serverAlbums) { album in
                        Button(album.name) {
                            perform { item in
                                if case .server(let id) = item.source {
                                    try await client.add(id: id, toAlbum: album.id)
                                } else {
                                    try await store.add(item, toDeviceAlbum: album.id)
                                }
                            }
                        }
                    }
                }
                Button("New Album", systemImage: "rectangle.stack") {
                    albumName = ""
                    namingAlbum = true
                }
            }
            Menu("Adjust Info", systemImage: "info.circle") {
                Button("Adjust Date & Time", systemImage: "calendar.badge.clock") { dating = item }
                Button("Adjust Location", systemImage: "mappin.circle") { locating = item }
            }
        }
    }

    /// The year is only worth showing when it isn't this one.
    private func day(_ date: Date) -> String {
        let thisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(thisYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    /// Just the time when the date is already the title.
    private func subtitle(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return place == nil ? time : "\(day(date))  \(time)"
    }

    private var bottomBar: some View {
        HStack {
            circle("square.and.arrow.up", "Share") { share() }
                .disabled(preparingShare)
            Spacer()
            HStack(spacing: 34) {
                Button("Favorite", systemImage: item?.isFavorite == true ? "heart.fill" : "heart") {
                    perform { try await store.toggleFavorite($0) }
                }
                Button("Info", systemImage: showInfo && !infoClosing ? "info.circle.fill" : "info.circle") {
                    if showInfo { infoClosing = true } else { showInfo = true }
                }
                Button("Edit", systemImage: "slider.horizontal.3") {
                    slideshow = false
                    showInfo = false
                    infoClosing = false
                    withAnimation(.easeInOut(duration: 0.25)) { editing = item }
                }
                .disabled(item?.isVideo != false)
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .tint(.primary)
            .padding(.horizontal, 22)
            .frame(height: 44)
            .glassEffect()
            Spacer()
            // The trash button is drawn above everything, so it can grow into its question.
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal)
    }

    /// The trash button, which turns into the confirmation and back, as in Photos.
    private var trash: some View {
        ZStack(alignment: .bottomTrailing) {
            if confirmTrash {
                // Tapping anywhere else puts the button back.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { askToDelete(false) }
            }
            GlassEffectContainer {
                if confirmTrash {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("This \(item?.isVideo == true ? "video" : "photo") will be deleted from the library. It will be in Recently Deleted.")
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                        Button {
                            askToDelete(false)
                            delete()
                        } label: {
                            Text(item?.isVideo == true ? "Delete Video" : "Delete Photo")
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(.primary.opacity(0.14), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding([.horizontal, .bottom], 14)
                    .padding(.top, 22)
                    .frame(width: 270)
                    .glassEffect(.regular, in: .rect(cornerRadius: 36))
                    .glassEffectID("trash", in: glass)
                } else {
                    Button {
                        // iOS shows its own confirmation for iPhone photos.
                        if item?.isOnDevice == true { delete() } else { askToDelete(true) }
                    } label: {
                        Image(systemName: "trash").font(.title3).frame(width: 44, height: 44).contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("trash", in: glass)
                    .accessibilityLabel("Delete")
                }
            }
            .padding(.horizontal)
        }
    }

    private func askToDelete(_ asking: Bool) {
        withAnimation(.bouncy(duration: 0.35)) { confirmTrash = asking }
    }

    private func circle(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(.primary)
        .accessibilityLabel(label)
    }

    private func perform(_ action: @escaping (LibraryItem) async throws -> Void) {
        guard let item else { return }
        Task {
            do { try await action(item) } catch {
                // Tapping "Don't Allow" on the system sheet isn't a failure.
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
        }
    }

    private func delete() {
        let items = store.shown
        guard let index = items.firstIndex(where: { $0.id == current }) else { return }
        let neighbor = index + 1 < items.count ? items[index + 1].id : index > 0 ? items[index - 1].id : nil
        perform { item in
            try await store.delete(item)
            if let neighbor { show(neighbor) } else { close() }
        }
    }

    private func share() {
        guard let item else { return }
        preparingShare = true
        Task {
            do { shared = SharedFile(url: try await PhotoDetails.exportFile(of: item, client: client)) }
            catch { self.error = error.localizedDescription }
            preparingShare = false
        }
    }
}

/// Fades a bar out of the way and back.
private struct Away: ViewModifier {
    let when: Bool

    func body(content: Content) -> some View {
        content
            .opacity(when ? 0 : 1)
            .allowsHitTesting(!when)
            .animation(.easeInOut(duration: 0.25), value: when)
    }
}
