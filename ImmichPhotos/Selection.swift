import SwiftUI

/// Fetches the files for sharing or copying, with a popup in the middle while it takes a while.
@MainActor @Observable
final class Exporter {
    struct Files: Identifiable { let id = UUID(); let urls: [URL] }
    struct Progress {
        var done = 0
        let total: Int
        /// Whether any of them has to come from Immich.
        let remote: Bool
    }

    var progress: Progress?
    /// Quick ones finish before the popup would show.
    var visible = false
    var shared: Files?
    var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func share(_ items: [LibraryItem], client: ImmichClient, done: @escaping () -> Void = {}) {
        fetch(items, client: client) { urls in
            self.shared = Files(urls: urls)
            done()
        }
    }

    func fetch(_ items: [LibraryItem], client: ImmichClient, then: @escaping ([URL]) -> Void) {
        guard !items.isEmpty, progress == nil else { return }
        progress = Progress(total: items.count, remote: items.contains { !$0.isOnDevice })
        task = Task {
            let delay = Task {
                try await Task.sleep(for: .milliseconds(300))
                visible = true
            }
            defer { delay.cancel() }
            do {
                var urls: [URL] = []
                for item in items {
                    urls.append(try await PhotoDetails.exportFile(of: item, client: client))
                    try Task.checkCancellation()
                    progress?.done += 1
                }
                finish()
                then(urls)
            } catch {
                // Cancelling has already put the popup away, and another download may be running.
                guard !Task.isCancelled else { return }
                finish()
                message = error.localizedDescription
            }
        }
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    private func finish() {
        progress = nil
        visible = false
    }
}

extension View {
    /// The download popup, the share sheet and any message from `exporter`.
    func sharing(_ exporter: Exporter) -> some View { modifier(Sharing(exporter: exporter)) }
}

private struct Sharing: ViewModifier {
    @Bindable var exporter: Exporter

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if exporter.visible, let progress = exporter.progress { popup(progress) }
                }
                .animation(.snappy(duration: 0.25), value: exporter.visible)
            }
            // Its own view, so that it doesn't compete with the page's other sheets.
            .background { Color.clear.sheet(item: $exporter.shared) { ShareSheet(urls: $0.urls) } }
            .alert("Photos", isPresented: Binding(get: { exporter.message != nil },
                                                  set: { if !$0 { exporter.message = nil } })) {
            } message: {
                Text(exporter.message ?? "")
            }
    }

    private func popup(_ progress: Exporter.Progress) -> some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                VStack(spacing: 2) {
                    Text(progress.remote ? "Downloading…" : "Preparing…").font(.headline)
                    if progress.total > 1 {
                        Text("\(min(progress.done + 1, progress.total)) of \(progress.total)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Cancel") { exporter.cancel() }.font(.subheadline.weight(.semibold))
            }
            .padding(24)
            .frame(minWidth: 180)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
        }
        .transition(.opacity)
    }
}

/// The ••• menu for the selected photos.
struct SelectionMenu: View {
    let store: LibraryStore
    let client: ImmichClient
    let exporter: Exporter
    let items: [LibraryItem]
    /// The album being looked at, which is left out of "Add To".
    var current: SearchCollection?
    let done: () -> Void
    var changed: () async -> Void = {}

    @AppStorage("recentAlbum") private var recent = ""
    @State private var chosen: [LibraryItem] = []
    @State private var hiding = false
    @State private var naming = false
    @State private var newName = ""
    @State private var dating = false
    @State private var locating = false
    @State private var playing = false

    var body: some View {
        let favorite = !items.isEmpty && items.allSatisfy(\.isFavorite)
        Menu {
            ControlGroup {
                Button("Copy", systemImage: "doc.on.doc") { copy() }
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    act { [items] in for item in items { try await store.duplicate(item) } }
                }
                .disabled(!items.contains(where: \.isOnDevice))
                if !items.isEmpty && items.allSatisfy(store.isTrashed) {
                    Button("Recover", systemImage: "arrow.uturn.backward") {
                        act { [items] in try await store.recover(items) }
                    }
                } else if !items.isEmpty && items.allSatisfy(store.isArchived) {
                    Button("Unhide", systemImage: "eye") { act { [items] in try await store.unhide(items) } }
                } else {
                    Button("Hide", systemImage: "eye.slash") {
                        chosen = items
                        // iOS shows its own confirmation when only iPhone photos are chosen.
                        if items.allSatisfy(\.isOnDevice) { hide() } else { hiding = true }
                    }
                }
            }
            Section {
                Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
                    act { [items] in
                        for item in items where item.isFavorite == favorite { try await store.toggleFavorite(item) }
                    }
                }
                Button("Start Slideshow", systemImage: "play.rectangle") {
                    chosen = items
                    playing = true
                }
            }
            Section {
                Menu("Add To", systemImage: "rectangle.stack.badge.plus") { addTo }
                Menu("Adjust Info", systemImage: "info.circle") {
                    Button("Adjust Date & Time", systemImage: "calendar") { chosen = items; dating = true }
                    Button("Adjust Location", systemImage: "mappin.and.ellipse") { chosen = items; locating = true }
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 30)
        }
        .menuOrder(.fixed)
        .disabled(items.isEmpty)
        .accessibilityLabel("More")
        .confirmationDialog("Photos only on Immich move to the Immich Archive.", isPresented: $hiding,
                            titleVisibility: .visible) {
            Button("Hide \(chosen.count) Item\(chosen.count == 1 ? "" : "s")", role: .destructive) { hide() }
        }
        .alert("New Album", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { createAlbum() }
        }
        .sheet(isPresented: $dating) {
            DateSheet(date: chosen.first?.date ?? .now) { date in
                act { [chosen] in for item in chosen { try await store.setDate(date, of: item) } }
            }
        }
        .sheet(isPresented: $locating) {
            if let first = chosen.first {
                LocationSheet(item: first) { place in
                    act { [chosen] in for item in chosen { try await store.setLocation(place, of: item) } }
                }
            }
        }
        .fullScreenCover(isPresented: $playing) {
            if let first = chosen.first {
                PhotoViewer(store: store, client: client, start: first.id, source: { chosen }, playing: true) { _ in
                } onClose: {
                    playing = false
                }
            }
        }
    }

    // MARK: Albums

    private var albums: [SearchCollection] {
        func list(_ albums: [Album], onDevice: Bool) -> [SearchCollection] {
            albums.filter { !(current?.onDevice == onDevice && current?.key == $0.id) }
                .map { SearchCollection(kind: .album, name: $0.name, key: $0.id, onDevice: onDevice) }
        }
        return (items.contains { $0.immichID != nil } ? list(store.serverAlbums, onDevice: false) : [])
            + (items.contains(where: \.isOnDevice) ? list(store.deviceAlbums, onDevice: true) : [])
    }

    @ViewBuilder private var addTo: some View {
        let all = albums
        Menu("Album", systemImage: "rectangle.stack") {
            ForEach([false, true], id: \.self) { onDevice in
                let some = all.filter { $0.onDevice == onDevice }
                if !some.isEmpty {
                    Section(onDevice ? "On This iPhone" : "Immich") {
                        ForEach(some) { album in Button(album.name) { add(to: album) } }
                    }
                }
            }
        }
        .disabled(all.isEmpty)
        Button("New Album", systemImage: "plus.rectangle.on.rectangle") {
            chosen = items
            newName = ""
            naming = true
        }
        if let album = all.first(where: { $0.key == recent }) {
            Section("Recents") {
                Button { add(to: album) } label: {
                    Label(album.name, systemImage: "clock")
                    Text("Album")
                }
            }
        }
    }

    private func add(to album: SearchCollection) {
        let fitting = items.filter { album.onDevice ? $0.isOnDevice : $0.immichID != nil }
        let skipped = items.count - fitting.count
        recent = album.key
        act { [fitting] in
            try await store.change(album, adding: true, fitting)
            if skipped > 0 { report(skipped, notOn: album.onDevice) }
        }
    }

    /// An Immich album if everything is on Immich, otherwise one where the first photo is.
    private func createAlbum() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let first = chosen.first else { return }
        let onDevice = !chosen.allSatisfy { $0.immichID != nil } && first.isOnDevice
        let fitting = chosen.filter { onDevice ? $0.isOnDevice : $0.immichID != nil }
        guard let start = fitting.first else { return }
        let skipped = chosen.count - fitting.count
        act {
            if !onDevice, start.isOnDevice {
                // On both places, and the album is wanted on Immich.
                try await client.createAlbum(named: name, with: start.immichID ?? "")
                await store.loadAlbums()
            } else {
                try await store.createAlbum(named: name, with: start)
            }
            if let made = (onDevice ? store.deviceAlbums : store.serverAlbums).last(where: { $0.name == name }) {
                recent = made.id
                try await store.change(SearchCollection(kind: .album, name: name, key: made.id, onDevice: onDevice),
                                       adding: true, Array(fitting.dropFirst()))
            }
            if skipped > 0 { report(skipped, notOn: onDevice) }
        }
    }

    private func report(_ count: Int, notOn onDevice: Bool) {
        let what = count == 1 ? "1 item was" : "\(count) items were"
        exporter.message = "\(what) left out, as they aren't on \(onDevice ? "this iPhone" : "Immich")."
    }

    // MARK: Actions

    private func copy() {
        exporter.fetch(items, client: client) { urls in
            UIPasteboard.general.itemProviders = urls.compactMap { NSItemProvider(contentsOf: $0) }
            done()
        }
    }

    private func hide() {
        act { [chosen] in try await store.hide(chosen) }
    }

    /// Leaves select mode once it has worked. Messages go to the page, which outlives this menu.
    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                await changed()
                done()
            } catch {
                // Tapping "Don't Allow" on a system sheet isn't a failure.
                if (error as NSError).code != 3072 { exporter.message = error.localizedDescription }
            }
        }
    }
}

/// The middle of the selection bar: what is selected, and a way to look at it.
struct ShowSelectedButton: View {
    let client: ImmichClient
    let items: [LibraryItem]
    @Binding var selected: Set<String>
    /// What to say instead of "Show Selected".
    var title: String?

    @State private var shown: Shown?

    private struct Shown: Identifiable { let id = UUID(); let items: [LibraryItem] }

    var body: some View {
        Button { shown = Shown(items: items) } label: {
            Text(items.isEmpty ? "Select Items" : title ?? "Show Selected (\(items.count))")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(height: 30)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.glass)
        .disabled(items.isEmpty)
        .sheet(item: $shown) { SelectedSheet(client: client, items: $0.items, selected: $selected) }
    }
}

private struct SelectedSheet: View {
    let client: ImmichClient
    /// What was selected when it opened; unticking one leaves it in place.
    let items: [LibraryItem]
    @Binding var selected: Set<String>

    @Environment(\.dismiss) private var dismiss
    @State private var large = false
    @State private var page: String?

    var body: some View {
        let count = items.count { selected.contains($0.id) }
        VStack(spacing: 0) {
            HStack {
                Button { large.toggle() } label: {
                    Image(systemName: large ? "square.grid.3x3" : "squares.below.rectangle").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(large ? "Grid" : "Large")
                Spacer()
                Text("\(count) Item\(count == 1 ? "" : "s") Selected").font(.headline).monospacedDigit()
                Spacer()
                Button { dismiss() } label: { Image(systemName: "checkmark").frame(width: 30, height: 30) }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Done")
            }
            .padding()
            if large { pager } else { grid }
        }
        .safeAreaInset(edge: .bottom) {
            Button { selected.subtract(items.map(\.id)) } label: {
                Text("Deselect All").font(.subheadline.weight(.semibold)).frame(height: 30).padding(.horizontal, 6)
            }
            .buttonStyle(.glass)
            .disabled(count == 0)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                ForEach(items) { item in
                    Thumbnail(item: item, client: client, pixels: 400)
                        .overlay(alignment: .bottomTrailing) { tick(item) }
                        .onTapGesture { toggle(item) }
                }
            }
        }
    }

    private var pager: some View {
        TabView(selection: $page) {
            ForEach(items) { item in
                Thumbnail(item: item, client: client, pixels: 1200, fit: true)
                    .overlay(alignment: .bottomTrailing) { tick(item) }
                    .onTapGesture { toggle(item) }
                    .padding(.horizontal)
                    .tag(Optional(item.id))
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    private func tick(_ item: LibraryItem) -> some View {
        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .blue)
            .font(.title3)
            .shadow(radius: 2)
            .padding(6)
    }

    private func toggle(_ item: LibraryItem) {
        if selected.remove(item.id) == nil { selected.insert(item.id) }
    }
}
