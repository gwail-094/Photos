import SwiftUI

extension ImmichPerson {
    var collection: SearchCollection {
        SearchCollection(kind: .person, name: name.isEmpty ? "Unnamed" : name, key: id)
    }

    var pinKey: String { "person:\(id)" }
}

/// People who belong together. Immich has no groups, so they are kept on this iPhone.
struct PeopleGroup: Codable, Hashable, Identifiable {
    var id = UUID()
    let name: String
    let members: [String]

    static func list(_ stored: String) -> [PeopleGroup] {
        (try? JSONDecoder().decode([PeopleGroup].self, from: Data(stored.utf8))) ?? []
    }

    static func store(_ groups: [PeopleGroup]) -> String {
        (try? JSONEncoder().encode(groups)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// The photos any of them is in.
    @MainActor func photos(in store: LibraryStore) async -> Set<String> {
        var all = Set<String>()
        for member in members {
            let person = SearchCollection(kind: .person, name: "", key: member)
            all.formUnion(await SearchModel.members(of: person, store: store))
        }
        return all
    }
}

/// A person's face on a tall card.
struct PersonCard: View {
    let person: ImmichPerson
    let client: ImmichClient
    let width: CGFloat

    static let shape: CGFloat = 1.35

    @Environment(\.lifted) private var lifted

    var body: some View {
        Color(.secondarySystemBackground)
            .frame(width: width, height: width * Self.shape)
            .overlay {
                Face(person: person.id, client: client)
                    .frame(width: width, height: width * Self.shape)
                    .allowsHitTesting(false)
            }
            .clipped()
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(person.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(10)
            }
            .overlay(alignment: .topTrailing) {
                if person.isFavorite == true {
                    Image(systemName: "heart.fill").font(.footnote).foregroundStyle(.white).shadow(radius: 2).padding(8)
                }
            }
            .clipShape(.rect(cornerRadius: lifted ? 0 : 16))
            .contentShape(.rect)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: lifted ? 0 : 16))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(person.name.isEmpty ? "Unnamed person" : person.name)
    }
}

/// The long-press menu of a person's card.
struct PersonMenu: ViewModifier {
    let store: LibraryStore
    let person: ImmichPerson
    let open: () -> Void
    let changed: () async -> Void

    @AppStorage("collectionPinned") private var pinned = Pins.standard
    @State private var naming = false
    @State private var name = ""
    @State private var hiding = false
    @State private var problem: String?

    private var called: String { person.name.isEmpty ? "This Person" : person.name }

    func body(content: Content) -> some View {
        let favorite = person.isFavorite == true
        let isPinned = Pins.list(pinned).contains(person.pinKey)
        content
            .contextMenu {
                Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
                    act { try await store.client.update(person: person.id, ["isFavorite": !favorite]) }
                }
                Button("Edit Name", systemImage: "person.crop.rectangle") {
                    name = person.name
                    naming = true
                }
                Divider()
                Button("Don’t Feature \(called)", systemImage: "xmark.circle", role: .destructive) {
                    act {
                        let theirs = try await store.client.search("metadata", ["personIds": [person.id], "size": 1000])
                        store.stopFeaturing(theirs)
                    }
                }
                Button("Hide \(called)", systemImage: "eye.slash", role: .destructive) { hiding = true }
                Divider()
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
                    withAnimation { pinned = Pins.toggled(person.pinKey, in: pinned) }
                }
            } preview: {
                PersonCard(person: person, client: store.client, width: 220)
                    .background { TapOpens(action: open) }
                    .environment(\.lifted, true)
            }
            .alert("Name", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let new = name.trimmingCharacters(in: .whitespaces)
                    act { try await store.client.update(person: person.id, ["name": new]) }
                }
            }
            .alert("\(called) will no longer appear in People, here or in Immich.",
                                isPresented: $hiding) {
                Button("Cancel", role: .cancel) {}
                Button("Hide \(called)", role: .destructive) {
                    act { try await store.client.update(person: person.id, ["isHidden": true]) }
                }
            }
            .alert("Something went wrong", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            } message: {
                Text(problem ?? "")
            }
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                await changed()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// Everyone Immich recognised, and the groups made of them.
struct PeoplePage: View {
    let store: LibraryStore
    let client: ImmichClient
    @Binding var data: CollectionsData
    let open: (CollectionPlace) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("peopleGroups") private var storedGroups = ""
    @AppStorage("peopleByName") private var byName = false
    @State private var width: CGFloat = 400
    @State private var choosing = false

    private var card: CGFloat { max((width - 48) / 3, 1) }
    private var groups: [PeopleGroup] { PeopleGroup.list(storedGroups) }

    private var people: [ImmichPerson] {
        guard byName else { return data.people }
        return data.people.sorted {
            // Those without a name go last.
            if $0.name.isEmpty != $1.name.isEmpty { return $1.name.isEmpty }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Groups").font(.title2.bold())
                if groups.isEmpty { noGroups } else { groupRow }
                HStack {
                    Text("People").font(.title2.bold())
                    Spacer()
                    Menu("Sort") {
                        Picker("Sort", selection: $byName) {
                            Text("Default").tag(false)
                            Text("By Name").tag(true)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color(.secondarySystemBackground), in: .capsule)
                }
                .padding(.top, 12)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(people) { person in
                        NavigationLink(value: CollectionPlace.group(person.collection)) {
                            PersonCard(person: person, client: client, width: card)
                        }
                        .buttonStyle(.plain)
                        .modifier(PersonMenu(store: store, person: person, open: { open(.group(person.collection)) },
                                             changed: reload))
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .fadingTopBar { header }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background(SwipeBack())
        .sheet(isPresented: $choosing) {
            GroupPicker(client: client, people: data.people) { members in
                let names = members.map(\.name).filter { !$0.isEmpty }
                let group = PeopleGroup(name: names.isEmpty ? "Group" : names.formatted(.list(type: .and)),
                                        members: members.map(\.id))
                storedGroups = PeopleGroup.store(groups + [group])
            }
        }
    }

    private func reload() async {
        var fresh = data
        await fresh.load(store: store)
        data = fresh
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.backward").frame(width: 30, height: 30) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Back")
            Text("People").font(.title2.bold())
            Spacer()
            Menu {
                // Immich finds people by itself; there is no adding one by hand.
                Button("Add People", systemImage: "person.badge.plus") {}.disabled(true)
                Button("Create New Group", systemImage: "person.3") { choosing = true }
                    .disabled(data.people.count < 2)
            } label: {
                Image(systemName: "plus").frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(.primary)
            .accessibilityLabel("Add")
        }
        .frame(minHeight: 44)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private var noGroups: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "person.3.fill").font(.title2)
            Spacer(minLength: 20)
            Text("No Groups").font(.subheadline.weight(.semibold))
            Text(data.people.count < 2 ? "Once Immich knows two people, you can group them."
                                       : "Tap + to group people who belong together.")
                .font(.footnote)
        }
        .foregroundStyle(.secondary)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .leading)
        .background(Color(.secondarySystemBackground).opacity(0.7), in: .rect(cornerRadius: 22))
    }

    private var groupRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(groups) { group in
                    NavigationLink(value: CollectionPlace.personGroup(group)) {
                        CollectionTile(title: group.name, side: card * 1.4) {
                            HStack(spacing: 1) {
                                ForEach(group.members.prefix(3), id: \.self) { member in
                                    Face(person: member, client: client)
                                        .frame(width: card * 1.4 / CGFloat(min(group.members.count, 3)),
                                               height: card * 1.4)
                                        .clipped()
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Group", systemImage: "trash", role: .destructive) {
                            withAnimation { storedGroups = PeopleGroup.store(groups.filter { $0.id != group.id }) }
                        }
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}

private struct GroupPicker: View {
    let client: ImmichClient
    let people: [ImmichPerson]
    let done: ([ImmichPerson]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var chosen = Set<String>()
    @State private var width: CGFloat = 400

    var body: some View {
        NavigationStack {
            ScrollView {
                Text("Choose people to include in your group photos.")
                    .font(.footnote).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(people) { person in
                        Button {
                            if chosen.remove(person.id) == nil { chosen.insert(person.id) }
                        } label: {
                            PersonCard(person: person, client: client, width: max((width - 48) / 3, 1))
                                .overlay(alignment: .bottomTrailing) {
                                    if chosen.contains(person.id) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .blue)
                                            .font(.title2)
                                            .padding(8)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .safeAreaBar(edge: .bottom) {
                Text(chosen.isEmpty ? "Select at Least Two People"
                     : "\(chosen.count) \(chosen.count == 1 ? "Person" : "People") Selected")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .glassEffect()
            }
            .navigationTitle("Select People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        done(people.filter { chosen.contains($0.id) })
                        dismiss()
                    }
                    .disabled(chosen.count < 2)
                }
            }
        }
    }
}
