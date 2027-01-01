import SwiftUI

/// Counts changes to people, so that their faces and names are read again.
@MainActor @Observable
final class FaceChanges {
    static let shared = FaceChanges()
    private(set) var count = 0

    func note() {
        count += 1
        // Immich cuts a new face picture a moment after being asked for one.
        Task {
            try? await Task.sleep(for: .seconds(2))
            count += 1
        }
    }
}

/// The people in a photo, as round faces in its corner. Tapping one opens what can be done.
struct FaceCircles: View {
    let item: LibraryItem
    let store: LibraryStore

    @State private var people: [ImmichPerson] = []
    @State private var showing: ImmichPerson?
    @State private var editing: ImmichPerson?
    @State private var removing: ImmichPerson?
    @State private var problem: String?

    private var client: ImmichClient { store.client }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(people) { person in
                Face(person: person.id, client: client)
                    .frame(width: 36, height: 36)
                    .clipShape(.circle)
                    .overlay { Circle().stroke(.white, lineWidth: 1.5) }
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                    // The menu grows out of what it is opened from, taking its shadow apart,
                    // so it opens from a clear circle on top and the face stays as it is.
                    .overlay {
                        Menu {
                            menu(person)
                        } label: {
                            Color.clear.frame(width: 36, height: 36).contentShape(.circle)
                        }
                        .accessibilityLabel(person.name.isEmpty ? "Unnamed person" : person.name)
                    }
            }
        }
        .task(id: "\(item.id) \(FaceChanges.shared.count)") {
            guard let id = item.immichID else { return }
            if let found = try? await client.people(of: id) { people = found }
        }
        .fullScreenCover(item: $showing) { person in
            NavigationStack {
                CollectionPage(store: store, client: client, place: .group(person.collection))
            }
        }
        .sheet(item: $editing) { PersonEditor(person: $0, store: store) }
        .confirmationDialog("Immich will remove this face from \(called(removing)).",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { person in
            Button("This is Not \(called(person))", role: .destructive) {
                act {
                    guard let id = item.immichID else { return }
                    try await client.removeFace(of: person.id, in: id)
                }
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
        } message: {
            Text(problem ?? "")
        }
    }

    private func called(_ person: ImmichPerson?) -> String {
        guard let name = person?.name, !name.isEmpty else { return "This Person" }
        return name
    }

    @ViewBuilder private func menu(_ person: ImmichPerson) -> some View {
        Button("All Photos of \(called(person))", systemImage: "rectangle.stack") { showing = person }
        Button("Make Album Cover", systemImage: "person.crop.rectangle") {
            act {
                guard let id = item.immichID else { return }
                try await client.update(person: person.id, ["featureFaceAssetId": id])
            }
        }
        Button("Edit Name and Photos", systemImage: "person.crop.rectangle.stack") { editing = person }
        Divider()
        Button("Don’t Feature \(called(person))", systemImage: "xmark.circle", role: .destructive) {
            act {
                let theirs = try await client.search("metadata", ["personIds": [person.id], "size": 1000])
                store.stopFeaturing(theirs)
            }
        }
        Button("This is Not \(called(person))", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
            removing = person
        }
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                FaceChanges.shared.note()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// A person's name and picture.
private struct PersonEditor: View {
    let person: ImmichPerson
    let store: LibraryStore

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var picture: LibraryItem?
    @State private var choosing = false
    @State private var saving = false
    @State private var problem: String?

    init(person: ImmichPerson, store: LibraryStore) {
        self.person = person
        self.store = store
        _name = State(initialValue: person.name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Button { choosing = true } label: {
                    Group {
                        if let picture {
                            Thumbnail(item: picture, client: store.client, pixels: 600)
                        } else {
                            Face(person: person.id, client: store.client)
                        }
                    }
                    .frame(width: 180, height: 180)
                    .clipShape(.rect(cornerRadius: 20))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "photo.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .blue)
                            .font(.title2)
                            .padding(6)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose Picture")
                TextField("Name", text: $name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.blue)
                    .submitLabel(.done)
                    .padding(.horizontal, 18)
                    .frame(height: 48)
                    .background(Color(.tertiarySystemBackground), in: .capsule)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", action: save)
                        .disabled(saving || (trimmed == person.name && picture == nil))
                }
            }
            .sheet(isPresented: $choosing) {
                PicturePicker(person: person, store: store, chosen: $picture)
            }
            .alert("Something went wrong", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func save() {
        var changes: [String: Any] = [:]
        if trimmed != person.name { changes["name"] = trimmed }
        if let id = picture?.immichID { changes["featureFaceAssetId"] = id }
        guard !changes.isEmpty else { return dismiss() }
        saving = true
        Task {
            do {
                try await store.client.update(person: person.id, changes)
                FaceChanges.shared.note()
                dismiss()
            } catch {
                problem = error.localizedDescription
                saving = false
            }
        }
    }
}

/// The photos a person is in, to pick their picture from.
private struct PicturePicker: View {
    let person: ImmichPerson
    let store: LibraryStore
    @Binding var chosen: LibraryItem?

    @Environment(\.dismiss) private var dismiss
    @State private var items: [LibraryItem]?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(items ?? []) { item in
                        Button {
                            chosen = item
                            dismiss()
                        } label: {
                            Thumbnail(item: item, client: store.client, pixels: 400)
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(alignment: .bottomTrailing) {
                                    if chosen?.id == item.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .blue)
                                            .font(.title2)
                                            .padding(6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .overlay { if items == nil { ProgressView() } }
            .navigationTitle(person.name.isEmpty ? "Choose Picture" : person.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
            .task {
                let theirs = await SearchModel.members(of: person.collection, store: store)
                items = store.items.filter { theirs.contains($0.id) && $0.immichID != nil && !$0.isVideo }.reversed()
            }
        }
    }
}
