import SwiftUI

/// What holding an album offers, and the sheets that go with it.
struct AlbumMenu: ViewModifier {
    let store: LibraryStore
    let card: CollectionsData.Card
    let cover: LibraryItem?
    /// Goes to the album.
    let open: () -> Void
    /// Reads the albums again.
    let changed: () async -> Void

    @AppStorage("collectionPinned") private var storedPinned = Pins.standard
    @State private var editing = false
    @State private var adding = false
    @State private var deleting = false
    @State private var error: String?

    func body(content: Content) -> some View {
        let key = Pins.key(album: card.collection)
        let pinned = Pins.list(storedPinned).contains(key)
        content
            .contextMenu {
                Button("Edit Title and Photos", systemImage: "pencil") { editing = true }
                Button("Add Photos", systemImage: "plus") { adding = true }
                Divider()
                Button("Delete Album", systemImage: "trash", role: .destructive) {
                    // iOS asks for its own albums.
                    if card.collection.onDevice { delete() } else { deleting = true }
                }
                Divider()
                Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                    withAnimation { storedPinned = Pins.toggled(key, in: storedPinned) }
                }
            } preview: {
                AlbumTile(card: card, item: cover, client: store.client, side: 280)
                    .background { TapOpens(action: open) }
            }
            .confirmationDialog("Delete “\(card.collection.name)” from Immich? The photos stay in your library.",
                                isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Album", role: .destructive) { delete() }
            }
            .sheet(isPresented: $editing) {
                AlbumEditor(store: store, album: card.collection, cover: cover) { _ in await changed() }
            }
            .sheet(isPresented: $adding) {
                AlbumPhotoPicker(store: store, album: card.collection, changed: changed)
            }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(error ?? "")
            }
    }

    private func delete() {
        Task {
            do {
                try await store.delete(card.collection)
                await changed()
            } catch {
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
        }
    }
}

/// A grid in which photos are ticked: by tapping, or by holding and dragging over several.
private struct PickGrid: View {
    let items: [LibraryItem]
    let client: ImmichClient
    @Binding var ticked: Set<String>

    @State private var position = ScrollPosition()
    @State private var scrolled: CGFloat = 0
    @State private var gridFrame = CGRect.zero
    @State private var area = CGRect.zero
    @State private var drag: Drag?
    @State private var autoScroll: Task<Void, Never>?

    private struct Drag {
        let anchor: Int
        let before: Set<String>
        /// Starting on a ticked photo unticks the ones dragged over.
        let removing: Bool
        var finger: CGPoint
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                ForEach(items) { item in
                    Thumbnail(item: item, client: client, pixels: 400)
                        .overlay { if ticked.contains(item.id) { Color.white.opacity(0.25) } }
                        .overlay(alignment: .bottomTrailing) {
                            if ticked.contains(item.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .blue)
                                    .font(.title3)
                                    .padding(6)
                            }
                        }
                        .onTapGesture {
                            if ticked.remove(item.id) == nil { ticked.insert(item.id) }
                        }
                        .accessibilityAddTraits(ticked.contains(item.id) ? [.isButton, .isSelected] : .isButton)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { gridFrame = $0 }
            .gesture(HoldAndDrag(isEnabled: true, changed: dragged, ended: endDrag))
        }
        .scrollPosition($position)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { area = $0 }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { scrolled = $1 }
    }

    private func index(at point: CGPoint) -> Int? {
        guard !items.isEmpty, gridFrame.width > 0 else { return nil }
        let side = (gridFrame.width + 2) / 3
        let column = min(max(Int((point.x - gridFrame.minX) / side), 0), 2)
        let row = max(Int((point.y - gridFrame.minY) / side), 0)
        return min(row * 3 + column, items.count - 1)
    }

    private func dragged(to point: CGPoint) {
        if drag == nil {
            guard let start = index(at: point) else { return }
            drag = Drag(anchor: start, before: ticked, removing: ticked.contains(items[start].id), finger: point)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            startAutoScroll()
        }
        drag?.finger = point
        update()
    }

    private func update() {
        guard let drag, let end = index(at: drag.finger) else { return }
        let range = items[min(drag.anchor, end)...max(drag.anchor, end)].map(\.id)
        ticked = drag.removing ? drag.before.subtracting(range) : drag.before.union(range)
    }

    /// Scrolls while the finger rests near the top or bottom of the sheet.
    private func startAutoScroll() {
        autoScroll?.cancel()
        autoScroll = Task {
            while !Task.isCancelled, let finger = drag?.finger {
                let speed = finger.y < area.minY + 90 ? (finger.y - area.minY - 90) / 8
                    : max(finger.y - (area.maxY - 90), 0) / 8
                if speed != 0 {
                    position.scrollTo(y: max(scrolled + speed, 0))
                    update()
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func endDrag() {
        autoScroll?.cancel()
        if drag != nil { position = ScrollPosition() }
        drag = nil
    }
}

struct AlbumEditor: View {
    let store: LibraryStore
    let album: SearchCollection
    var cover: LibraryItem?
    let changed: (_ name: String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picture: LibraryItem?
    @State private var adding = false
    @State private var saving = false
    @State private var error: String?

    private var title: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Color(.secondarySystemBackground)
                        .frame(width: 190, height: 190)
                        .overlay {
                            if let picture {
                                Thumbnail(item: picture, client: store.client, pixels: 600)
                            } else {
                                Image(systemName: "photo.on.rectangle").font(.largeTitle).foregroundStyle(.tertiary)
                            }
                        }
                        .clipShape(.rect(cornerRadius: 20))
                    Button("Add Photos") { adding = true }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    HStack {
                        TextField("Album Name", text: $name)
                            .fontWeight(.semibold)
                        if !name.isEmpty {
                            Button("Clear", systemImage: "xmark.circle.fill") { name = "" }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                    .background(Color(.secondarySystemBackground), in: .capsule)
                    .padding(.horizontal)
                    .padding(.top, 16)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                }
                .padding(.top, 8)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { save() }.disabled(saving || title.isEmpty)
                }
            }
            .sheet(isPresented: $adding) {
                AlbumPhotoPicker(store: store, album: album) { await changed(title) }
            }
            .task {
                name = album.name
                if let cover {
                    picture = cover
                } else {
                    let ids = await SearchModel.members(of: album, store: store)
                    picture = store.items.last { ids.contains($0.id) }
                }
            }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                if title != album.name { try await store.rename(album, to: title) }
                await changed(title)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}

struct AlbumPhotoPicker: View {
    let store: LibraryStore
    let album: SearchCollection
    let changed: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choices: [LibraryItem] = []
    @State private var ticked = Set<String>()
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            PickGrid(items: choices, client: store.client, ticked: $ticked)
                .safeAreaInset(edge: .top) {
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                }
                .navigationTitle(ticked.isEmpty ? "Add Photos" : "\(ticked.count) Selected")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add", systemImage: "checkmark") { save() }.disabled(saving || ticked.isEmpty)
                    }
                }
                .task {
                    let there = await SearchModel.members(of: album, store: store)
                    // Newest first. Each kind of album only takes its own photos.
                    choices = store.items.reversed().filter {
                        !there.contains($0.id) && (album.onDevice ? $0.isOnDevice : $0.immichID != nil)
                    }
                }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try await store.change(album, adding: true, choices.filter { ticked.contains($0.id) })
                await changed()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
