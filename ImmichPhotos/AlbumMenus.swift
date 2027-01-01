import SwiftUI

/// What holding an album offers, and the sheets that go with it.
struct AlbumMenu: ViewModifier {
    let store: LibraryStore
    let card: CollectionsData.Card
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
            }
            .confirmationDialog("Delete “\(card.collection.name)” from Immich? The photos stay in your library.",
                                isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Album", role: .destructive) { delete() }
            }
            .sheet(isPresented: $editing) {
                AlbumEditor(store: store, album: card.collection, changed: changed)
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

/// A grid in which photos are ticked.
private struct TickGrid: View {
    let items: [LibraryItem]
    let client: ImmichClient
    @Binding var ticked: Set<String>
    let symbol: String
    let tint: Color

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
            ForEach(items) { item in
                Thumbnail(item: item, client: client, pixels: 400)
                    .overlay(alignment: .bottomTrailing) {
                        if ticked.contains(item.id) {
                            Image(systemName: symbol)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, tint)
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
    }
}

private struct AlbumEditor: View {
    let store: LibraryStore
    let album: SearchCollection
    let changed: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: [LibraryItem] = []
    @State private var removing = Set<String>()
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Title", text: $name)
                        .font(.title3.weight(.semibold))
                        .padding(14)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
                        .padding(.horizontal)
                    if !members.isEmpty {
                        Text("Tap photos to take them out of the album.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                    }
                    TickGrid(items: members, client: store.client, ticked: $removing,
                             symbol: "minus.circle.fill", tint: .red)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                }
                .padding(.top, 8)
            }
            .navigationTitle("Edit Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save() }.disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                name = album.name
                let ids = await SearchModel.members(of: album, store: store)
                members = store.items.filter { ids.contains($0.id) }
            }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                let title = name.trimmingCharacters(in: .whitespaces)
                if title != album.name { try await store.rename(album, to: title) }
                try await store.change(album, adding: false, members.filter { removing.contains($0.id) })
                await changed()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}

private struct AlbumPhotoPicker: View {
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
            ScrollView {
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
                TickGrid(items: choices, client: store.client, ticked: $ticked,
                         symbol: "checkmark.circle.fill", tint: .blue)
            }
            .navigationTitle(ticked.isEmpty ? "Add Photos" : "\(ticked.count) Selected")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }.disabled(saving || ticked.isEmpty)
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
