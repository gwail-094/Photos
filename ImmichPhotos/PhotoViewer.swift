import SwiftUI

/// A pull down to close. Only the few things that move with it read it, so the viewer
/// isn't rebuilt on every frame of the drag.
@MainActor @Observable
private final class Pull {
    var active = false
    var offset = CGSize.zero

    func reset() {
        active = false
        offset = .zero
    }

    func scale(in height: CGFloat) -> CGFloat { max(1 - max(offset.height, 0) / max(height, 1), 0.5) }
    func fade(in height: CGFloat) -> Double { max(1 - max(offset.height, 0) * 1.5 / max(height, 1), 0) }
}

private struct Pulled: ViewModifier {
    let pull: Pull
    let height: CGFloat

    func body(content: Content) -> some View {
        content.scaleEffect(pull.scale(in: height)).offset(pull.offset)
    }
}

private struct PulledFade: ViewModifier {
    let pull: Pull
    let height: CGFloat
    let progress: Double
    /// The background behind the photo, which thins out more slowly than the buttons.
    var behind = false

    func body(content: Content) -> some View {
        let fade = pull.fade(in: height)
        content.opacity(progress * (behind ? fade : max(fade * 2 - 1, 0)))
    }
}

struct PhotoViewer: View {
    let store: LibraryStore
    let client: ImmichClient
    /// What to page through, when it isn't the library.
    let source: (() -> [LibraryItem])?
    private var list: [LibraryItem] { source?() ?? store.shown }
    /// Tells the grid which photo is open, scrolling to it if needed.
    let onShowing: (String) -> Void
    let onClose: () -> Void
    /// Where an item's thumbnail is on screen, if it is, for the photo to fly from and back to.
    var cellFrame: (String) -> CGRect? = { _ in nil }
    /// The photo has arrived back on its thumbnail.
    var onLanded: () -> Void = {}
    @State private var flight = Flight()
    /// The photo has arrived and the pager shows it.
    @State private var landed = false
    /// How much of the viewer is there, from 0 over the grid to 1.
    @State private var progress = 0.0
    @State private var pull = Pull()
    @State private var closing = false
    @State private var motion = InfoMotion()
    @State private var playback = Playback()
    @State private var linking: LinkTarget?
    /// True while a finger is pulling the details up.
    @State private var raising = false
    @State private var places: [String: String] = [:]
    @State private var zoomed = false
    /// The thumbnail strip is being dragged through.
    @State private var scrubbingStrip = false
    @State private var screen = CGSize.zero
    @State private var current: String
    @State private var pagerID: String?
    @State private var paging = PagerPosition()
    /// The place in the list around which pages are made.
    @State private var middle = 0
    @State private var swiping = false
    @State private var typing = false
    @State private var editing: LibraryItem?
    @State private var chromeHidden = false
    @State private var showInfo = false
    @State private var infoClosing = false
    @State private var infoVersion = 0
    @State private var slideshow: SlideshowRequest?
    @State private var confirmHide = false
    @State private var confirmRevert = false
    @State private var namingAlbum = false
    @State private var albumName = ""
    @State private var dating: LibraryItem?
    @State private var locating: LibraryItem?
    @State private var confirmTrash = false
    @Namespace private var glass
    @State private var exporter = Exporter()
    @State private var error: String?
    @State private var index = 0

    init(store: LibraryStore, client: ImmichClient, start: String, source: (() -> [LibraryItem])? = nil,
         onShowing: @escaping (String) -> Void, onClose: @escaping () -> Void,
         cellFrame: @escaping (String) -> CGRect? = { _ in nil }, onLanded: @escaping () -> Void = {}) {
        self.cellFrame = cellFrame
        self.onLanded = onLanded
        self.store = store
        self.client = client
        self.source = source
        self.onShowing = onShowing
        self.onClose = onClose
        _current = State(initialValue: start)
        _pagerID = State(initialValue: start)
    }

    private var item: LibraryItem? { list.first { $0.id == current } }

    var body: some View {
        let items = list
        pager(items)
            .scrollDisabled(pull.active)
            .modifier(Pulled(pull: pull, height: screen.height))
            // While the details are up, they show the photo themselves.
            .opacity(landed && !closing && !showInfo ? 1 : 0)
            .animation(nil, value: landed)
            .animation(nil, value: showInfo)
            .gesture(pullUp)
            .gesture(pullDown)
            .background { measure }
            .overlay {
                if showInfo, let item {
                    InfoPanel(item: item, store: store, client: client, version: infoVersion, closing: infoClosing,
                              resting: restingFrame(aspect: item.aspect), motion: motion, held: raising,
                              corner: corner(for: item.aspect),
                              video: item.isVideo && playback.surface?.video.player === playback.player
                                  ? playback.surface : nil) {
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
            // The photo flies beneath the bars, so the video's controls stay in front of it.
            .overlay { FlightStage(flight: flight).allowsHitTesting(false) }
            .ignoresSafeArea()
            .safeAreaInset(edge: .top) {
                if !chromeHidden {
                    topBar.modifier(PulledFade(pull: pull, height: screen.height, progress: progress)).modifier(Away(when: showInfo && !infoClosing))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !chromeHidden && !typing {
                    VStack(spacing: 14) {
                        if item?.isVideo == true && playback.player != nil {
                            VideoBar(playback: playback, idle: showInfo && !infoClosing)
                                .modifier(Away(when: showInfo && !infoClosing))
                        }
                        // Scrubbing leaves only the video and its bar.
                        FilmStrip(items: items, client: client, current: current, pager: paging) {
                            show($0)
                        } scrubbed: {
                            scrubbingStrip = $0
                        }
                            // A zoomed photo keeps the buttons but not the strip.
                            .modifier(Away(when: (showInfo && !infoClosing) || zoomed))
                            .opacity(playback.scrubbing ? 0 : 1)
                        bottomBar
                            .opacity(playback.scrubbing ? 0 : 1)
                    }
                    .modifier(PulledFade(pull: pull, height: screen.height, progress: progress))
                }
            }
            // Fading this, not the whole screen, leaves the grid visible behind the photo.
            .background {
                (chromeHidden ? Color.black : Color(.systemBackground))
                    .modifier(PulledFade(pull: pull, height: screen.height, progress: progress, behind: true))
                    .ignoresSafeArea()
            }
            .allowsHitTesting(!closing)
            .presentationBackground(.clear)
            .overlay(alignment: .bottomTrailing) {
                if !chromeHidden && !typing { trash.opacity(playback.scrubbing ? 0 : 1).modifier(PulledFade(pull: pull, height: screen.height, progress: progress)) }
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
            // Only once it rests: the grid behind follows along, which is too much work for every photo passed.
            .task(id: scrubbingStrip ? "" : current) {
                guard !scrubbingStrip else { return }
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                onShowing(current)
                store.viewed(current)
            }
            .onChange(of: editing?.id) { _, editing in
                if editing != nil { playback.pause() }
            }
            .statusBarHidden(chromeHidden || showInfo)
            // A change such as unfavoriting under "Favorites" can remove the open photo.
            .onChange(of: current, initial: true) {
                index = list.firstIndex { $0.id == current } ?? index
            }
            .onChange(of: list.map(\.id)) { _, ids in
                if ids.contains(current) { return }
                if ids.isEmpty { close() } else { show(ids[min(index, ids.count - 1)]) }
            }
            // Look up iPhone places a little ahead, so the title is ready before you get there.
            .task(id: current) {
                let list = self.list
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
            .alert("Remove all edits from this \(item?.isVideo == true ? "video" : "photo")?", isPresented: $confirmRevert) {
                Button("Cancel", role: .cancel) {}
                Button("Revert to Original", role: .destructive) {
                    // Saving no edits at all is what puts a photo back.
                    perform { try await EditSource.load($0, client: client).save(EditRecipe(), of: $0, store: store, client: client) }
                }
            }
            .alert("This photo is only on Immich.", isPresented: $confirmHide) {
                Button("Cancel", role: .cancel) {}
                Button("Move to Immich Archive", role: .destructive) { perform { try await store.hide($0) } }
            }
            // Gets out of the way of a search from Siri, unless that would lose an edit.
            .onChange(of: SiriSearch.shared.count) { if editing == nil { close() } }
            .sharing(exporter)
            .slideshow($slideshow, store: store, client: client)
            .sharedLink($linking, client: client)
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(error ?? "")
            }
    }

    // MARK: Opening and closing

    /// Where the photo rests when open, matching how the pager lays it out.
    private func restingFrame(aspect: CGFloat) -> CGRect {
        PhotoLayout.frame(aspect: aspect, screen: screen, chrome: !chromeHidden)
    }

    private func corner(for aspect: CGFloat) -> CGFloat {
        PhotoLayout.corner(of: restingFrame(aspect: aspect), screen: screen, chrome: !chromeHidden)
    }

    private var measure: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    screen = proxy.size
                    open()
                }
                .onChange(of: proxy.size) { _, size in screen = size }
        }
        .ignoresSafeArea()
    }

    private static let fading = Animation.smooth(duration: Flight.duration)

    /// The shape of the picture in hand, which an edit can have changed.
    private func shape(_ image: UIImage?) -> CGFloat {
        if let image, image.size.height > 0 { image.size.width / image.size.height } else { item?.aspect ?? 1 }
    }

    private func open() {
        guard progress == 0, !closing else { return }
        onShowing(current)
        // Without a thumbnail to fly from, or a picture to fly, just fade in.
        guard let from = cellFrame(current), let picture = Sharp.picture(current) else {
            landed = true
            withAnimation(Self.fading) { progress = 1 }
            Task { await repage() }
            return
        }
        flight.lift(picture, at: from, radius: 0)
        let aspect = shape(picture)
        flight.fly(to: restingFrame(aspect: aspect), radius: corner(for: aspect)) {
            Task {
                await repage()
                guard !closing else { return }
                landed = true
                flight.land()
            }
        }
        withAnimation(Self.fading) { progress = 1 }
    }

    /// In a short list the pager can come up on its first page. Asking again while it is still
    /// hidden, and after the flight, keeps that work out of the animation.
    private func repage() async {
        pagerID = nil
        await Task.yield()
        pagerID = current
    }

    private func close() {
        guard !closing else { return }
        closing = true
        showInfo = false
        playback.pause()
        let picture = Sharp.picture(current)
        let pullScale = pull.scale(in: screen.height)
        let pullFade = pull.fade(in: screen.height)
        // Start from wherever the photo is now, including a pull or a flight still under way.
        if !flight.isUp || landed {
            let rest = restingFrame(aspect: shape(picture))
            let size = CGSize(width: rest.width * pullScale, height: rest.height * pullScale)
            let move = pull.offset
            let center = CGPoint(x: screen.width / 2 + (rest.midX - screen.width / 2) * pullScale + move.width,
                                 y: screen.height / 2 + (rest.midY - screen.height / 2) * pullScale + move.height)
            flight.lift(picture, at: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                            width: size.width, height: size.height),
                        radius: corner(for: shape(picture)) * pullScale)
        }
        onShowing(current)  // brings its thumbnail on screen if you swiped far
        progress *= pullFade
        pull.reset()
        Task {
            // A cell just scrolled to needs a moment to report where it is.
            if cellFrame(current) == nil { try? await Task.sleep(for: .milliseconds(50)) }
            let target = cellFrame(current)
            withAnimation(Self.fading) { progress = 0 }
            let middle = CGRect(x: screen.width / 2 - 40, y: screen.height / 2 - 40, width: 80, height: 80)
            if target == nil { flight.land(fading: 0.2) }
            flight.fly(to: target ?? middle, radius: 0) {
                // It has to outlive the viewer, which is about to go.
                flight.raise()
                onClose()
                onLanded()
                // The thumbnail is back underneath before this one goes.
                flight.land(fading: 0.05)
            }
        }
    }

    /// Fades over to the library, which scrolls to this photo and points it out.
    private func showInLibrary() {
        guard !closing else { return }
        closing = true
        playback.pause()
        let id = current
        Dissolve.over {
            onLanded()
            onClose()
            Task { store.reveal = id }
        }
    }

    private func openInfo() {
        motion.progress = 0
        infoClosing = false
        showInfo = true
    }

    /// Pull the photo up for its details.
    private var pullUp: VerticalPull {
        VerticalPull(isEnabled: raising || (!zoomed && !showInfo)) {
            raising = true
            openInfo()
        } moved: { move in
            if raising { motion.progress = min(max(-move.height / 320, 0), 1) }
        } ended: { end in
            guard raising else { return }
            raising = false
            if let end, motion.progress > 0.35 || end.speed > 300 {
                withAnimation(InfoPanel.sliding) { motion.progress = 1 }
            } else {
                infoClosing = true
            }
        }
    }

    /// Pull the photo down to close: it shrinks and follows the finger.
    private var pullDown: VerticalPull {
        VerticalPull(up: false, isEnabled: pull.active || (!zoomed && !showInfo && editing == nil && !closing)) {
            pull.active = true
        } moved: { move in
            if pull.active { pull.offset = move }
        } ended: { end in
            guard pull.active else { return }
            if let end, end.speed > 500 || (end.distance > screen.height * 0.18 && end.speed > -100) {
                close()
            } else {
                withAnimation(Self.fading) { pull.reset() }
            }
        }
    }

    /// Photos sit this far apart on each side while swiping between them.
    private static let gutter = 20.0

    /// How many pages are made on each side. A lazy stack builds every page before the one on
    /// screen, which for a recent photo would be the whole library, on every redraw.
    private static let reach = 15

    private func made(_ items: [LibraryItem]) -> Range<Int> {
        let here = items.firstIndex { $0.id == current } ?? 0
        let centre = abs(here - middle) < Self.reach ? middle : here
        return max(centre - Self.reach, 0)..<min(centre + Self.reach + 1, items.count)
    }

    /// Moves the made pages along, once nothing is in motion.
    private func recentre() {
        guard let here = list.firstIndex(where: { $0.id == current }), abs(here - middle) > 5 else { return }
        middle = here
    }

    private func pager(_ items: [LibraryItem]) -> some View {
        let range = made(items)
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items[range]) { item in
                    MediaPage(item: item, client: client, isCurrent: item.id == current, playback: playback,
                              chrome: !chromeHidden, passing: scrubbingStrip,
                              lent: showInfo && item.id == current) {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
                    } onZoom: {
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
            if !swiping {
                paging.value = nil
                recentre()
            }
        }
        .onScrollGeometryChange(for: Double.self) {
            $0.containerSize.width > 0 ? ($0.contentOffset.x + $0.contentInsets.leading) / $0.containerSize.width : 0
        } action: { _, value in
            if swiping { paging.value = min(max(value + Double(range.lowerBound), 0), Double(max(items.count - 1, 0))) }
        }
        .onChange(of: pagerID) { _, id in
            guard let id, id != current else { return }
            current = id
            zoomed = false
        }
        .padding(.horizontal, -Self.gutter)
        .onAppear { recentre() }
        .onChange(of: scrubbingStrip) { if !scrubbingStrip { recentre() } }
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
                Button { openInfo() } label: {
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
            // Looking at a set of photos, this finds the open one in the library.
            if source != nil && store.item(current) != nil {
                circle("photo.on.rectangle", "Show in Library") { showInLibrary() }
            }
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
            if store.isTrashed(item) {
                Button("Recover", systemImage: "arrow.uturn.backward") { perform { try await store.recover([$0]) } }
            } else if store.isArchived(item) {
                Button("Unhide", systemImage: "eye") { perform { try await store.unhide([$0]) } }
            } else {
                Button("Hide", systemImage: "eye.slash") {
                    // iOS shows its own confirmation for iPhone photos.
                    if item.isOnDevice { perform { try await store.hide($0) } } else { confirmHide = true }
                }
            }
        }
        Section {
            if let id = item.immichID, !store.isTrashed(item) {
                Button("Create Link", systemImage: "link") { linking = LinkTarget(assets: [id]) }
            }
            Button("Start Slideshow", systemImage: "play.rectangle") {
                playback.pause()
                slideshow = SlideshowRequest(items: list, start: current)
            }
        }
        if item.isEdited {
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
                .disabled(exporter.progress != nil)
            Spacer()
            HStack(spacing: 34) {
                Button("Favorite", systemImage: item?.isFavorite == true ? "heart.fill" : "heart") {
                    perform { try await store.toggleFavorite($0) }
                }
                Button("Info", systemImage: showInfo && !infoClosing ? "info.circle.fill" : "info.circle") {
                    if showInfo { infoClosing = true } else { openInfo() }
                }
                Button("Edit", systemImage: "slider.horizontal.3") {
                    showInfo = false
                    infoClosing = false
                    withAnimation(.easeInOut(duration: 0.25)) { editing = item }
                }
                .disabled(item == nil)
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
                        Text(item.map(store.isTrashed) == true
                             ? "This \(item?.isVideo == true ? "video" : "photo") will be permanently deleted from Immich. This can't be undone."
                             : "This \(item?.isVideo == true ? "video" : "photo") will be deleted from the library. It will be in Recently Deleted.")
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
        let items = list
        guard let index = items.firstIndex(where: { $0.id == current }) else { return }
        let neighbor = index + 1 < items.count ? items[index + 1].id : index > 0 ? items[index - 1].id : nil
        perform { item in
            try await store.delete(item)
            if let neighbor { show(neighbor) } else { close() }
        }
    }

    private func share() {
        guard let item else { return }
        exporter.share([item], client: client)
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
