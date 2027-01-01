import SwiftUI

/// The switches on the settings pages. All are on until turned off.
enum Preference {
    static let autoPlay = "autoPlayVideos"
    static let loop = "loopVideos"
    static let fullHDR = "viewFullHDR"
    static let zoomToFill = "zoomToFill"
    static let featured = "featuredContent"
    static let originals = "loadOriginals"
    /// Off until turned on, unlike the rest.
    static let ratings = "ratingsControl"

    static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

/// Who is signed in and the app's settings, opened from the picture in Collections.
struct AccountSheet: View {
    let store: LibraryStore
    let avatar: UIImage?
    let reload: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var name = ""
    @State private var storage: ImmichStorage?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 10) {
                        Group {
                            if let avatar {
                                Image(uiImage: avatar).resizable().scaledToFill()
                            } else {
                                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 100, height: 100)
                        .clipShape(.circle)
                        Text(name.isEmpty ? " " : name).font(.title.bold())
                        Text(counts).font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                if let storage {
                    Section("Server Storage") {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: min(max(storage.diskUsagePercentage / 100, 0), 1))
                            Text("\(storage.diskUse) of \(storage.diskSize) used")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("App Settings") {
                    NavigationLink("Backup") { BackupSettings(store: store) }
                    NavigationLink("Sharing") { SharingSettings(client: store.client) }
                    NavigationLink("View Options") { ViewSettings(store: store) }
                    NavigationLink("Featured") { FeaturedSettings() }
                    NavigationLink("Immich") { ImmichSettings(store: store, reload: reload) }
                }
                Section {
                    // The app's own page in the Settings app, where photo access is.
                    Button("iPhoto Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task { name = (try? await store.client.accountName()) ?? "" }
        // A key without the permission for it just leaves the bar out.
        .task { storage = try? await store.client.storage() }
    }

    private var counts: String {
        let videos = store.items.count(where: \.isVideo)
        let photos = store.items.count - videos
        return "\(photos.formatted()) Photo\(photos == 1 ? "" : "s"), \(videos.formatted()) Video\(videos == 1 ? "" : "s")"
    }
}

private struct SharingSettings: View {
    let client: ImmichClient

    var body: some View {
        List {
            Section {
                NavigationLink("Shared Links") { SharedLinksPage(client: client) }
            }
            Section {
                Link("Partner Sharing", destination: client.webPage("user-settings"))
            } header: {
                Text("Shared Library")
            } footer: {
                Text("Immich shares a whole library with a partner. This is set up on your server's website.")
            }
        }
        .navigationTitle("Sharing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ViewSettings: View {
    let store: LibraryStore

    @AppStorage(Preference.autoPlay) private var autoPlay = true
    @AppStorage(Preference.loop) private var loop = true
    @AppStorage(Preference.fullHDR) private var fullHDR = true
    @AppStorage(Preference.zoomToFill) private var zoomToFill = true
    @AppStorage(Preference.ratings) private var ratings = false

    var body: some View {
        List {
            Section {
                Toggle("Auto-Play Videos", isOn: $autoPlay)
                Toggle("Loop Videos", isOn: $loop)
                Toggle("View Full HDR", isOn: $fullHDR)
            } footer: {
                Text("Full HDR adjusts the display to show the complete dynamic range of photos.")
            }
            Section {
                Toggle("Zoom to Fill Screen", isOn: $zoomToFill)
            } footer: {
                Text("When viewing a photo without the bars, zoom slightly to fit the screen size.")
            }
            Section {
                NavigationLink("Manage Keywords") { KeywordSettings(client: store.client) }
            }
            Section {
                Toggle("Ratings Control", isOn: $ratings)
            } footer: {
                Text("Show star ratings in a photo's info, to set and view them.")
            }
        }
        .navigationTitle("View Options")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct KeywordSettings: View {
    let client: ImmichClient

    @State private var keywords: [ImmichTag]?
    @State private var adding = false
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        List {
            ForEach(keywords ?? []) { keyword in
                Text(keyword.value)
            }
            .onDelete { offsets in
                let gone = offsets.compactMap { keywords?[$0] }
                act { for keyword in gone { try await client.delete(keyword: keyword.id) } }
            }
        }
        .overlay {
            if keywords?.isEmpty == true {
                ContentUnavailableView("No Keywords", systemImage: "tag")
            } else if keywords == nil && problem == nil {
                ProgressView()
            }
        }
        .navigationTitle("Keywords")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Keyword", systemImage: "plus") { name = ""; adding = true }
            }
        }
        .alert("New Keyword", isPresented: $adding) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                let new = name.trimmingCharacters(in: .whitespaces)
                if !new.isEmpty { act { _ = try await client.keyword(named: new) } }
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
        } message: {
            Text(problem ?? "")
        }
        .task { act {} }
    }

    /// Does it, then reads the keywords again.
    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                keywords = try await client.allKeywords().sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

private struct FeaturedSettings: View {
    @AppStorage(Preference.featured) private var featured = true

    var body: some View {
        List {
            Section {
                Toggle("Featured Content", isOn: $featured)
            } header: {
                Text("Featured")
            } footer: {
                Text("Show Featured Photos and Memories in Collections.")
            }
        }
        .navigationTitle("Featured")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ImmichSettings: View {
    let store: LibraryStore
    let reload: () async -> Void

    @Environment(Session.self) private var session
    @State private var reloading = false
    @State private var leaving = false
    @AppStorage(Preference.originals) private var originals = true

    var body: some View {
        @Bindable var store = store
        List {
            Section("Server") {
                Text(store.client.webPage("").host() ?? "")
            }
            Section {
                Picker("Show", selection: $store.source) {
                    ForEach(LibrarySource.allCases, id: \.self) { Text($0.rawValue) }
                }
                Button {
                    reloading = true
                    Task {
                        await reload()
                        reloading = false
                    }
                } label: {
                    HStack {
                        Text("Reload")
                        Spacer()
                        if reloading { ProgressView() }
                    }
                }
                .disabled(reloading)
            }
            Section {
                Toggle("Load Original Photos", isOn: $originals)
            } footer: {
                Text("Off shows smaller versions, which saves mobile data. Zooming in still loads the original.")
            }
            Section {
                Button("Sign Out", role: .destructive) { leaving = true }
                    .alert("Sign out of Immich? Your photos stay where they are.",
                                        isPresented: $leaving) {
                        Button("Cancel", role: .cancel) {}
                        Button("Sign Out", role: .destructive, action: session.logOut)
                    }
            }
        }
        .navigationTitle("Immich")
        .navigationBarTitleDisplayMode(.inline)
    }
}
