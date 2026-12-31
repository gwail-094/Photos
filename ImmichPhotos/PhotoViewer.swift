import SwiftUI

struct PhotoViewer: View {
    let store: LibraryStore
    let client: ImmichClient

    @Environment(\.dismiss) private var dismiss
    @State private var current: String
    @State private var pagerID: String?
    @State private var stripID: String?
    @State private var scrubbing = false
    @State private var chromeHidden = false
    @State private var showInfo = false
    @State private var confirmTrash = false
    @State private var shared: SharedFile?
    @State private var preparingShare = false
    @State private var place: String?
    @State private var error: String?
    @State private var index = 0

    init(store: LibraryStore, client: ImmichClient, start: String) {
        self.store = store
        self.client = client
        _current = State(initialValue: start)
        _pagerID = State(initialValue: start)
    }

    private var item: LibraryItem? { store.shown.first { $0.id == current } }

    var body: some View {
        let items = store.shown
        pager(items)
            .background(chromeHidden ? Color.black : Color(.systemBackground))
            .ignoresSafeArea()
            .safeAreaInset(edge: .top) { if !chromeHidden { topBar } }
            .safeAreaInset(edge: .bottom) {
                if !chromeHidden {
                    VStack(spacing: 14) {
                        strip(items)
                        bottomBar
                    }
                }
            }
            .background(chromeHidden ? Color.black : Color(.systemBackground))
            .statusBarHidden(chromeHidden)
            // A change such as unfavoriting under "Favorites" can remove the open photo.
            .onChange(of: current, initial: true) {
                index = store.shown.firstIndex { $0.id == current } ?? index
            }
            .onChange(of: store.shown.map(\.id)) { _, ids in
                if ids.contains(current) { return }
                if ids.isEmpty { dismiss() } else { show(ids[min(index, ids.count - 1)]) }
            }
            .task(id: current) {
                place = nil
                if let item { place = await PhotoDetails.place(of: item, client: client) }
            }
            .sheet(isPresented: $showInfo) {
                if let item { InfoSheet(item: item, client: client) }
            }
            .sheet(item: $shared) { ShareSheet(url: $0.url) }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            } message: {
                Text(error ?? "")
            }
    }

    private func pager(_ items: [LibraryItem]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    MediaPage(item: item, client: client, isCurrent: item.id == current) {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
                    } onZoom: {
                        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = true }
                    }
                    .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $pagerID)
        .onChange(of: pagerID) { _, id in
            guard !scrubbing, let id, id != current else { return }
            current = id
            withAnimation { stripID = id }
        }
    }

    private func strip(_ items: [LibraryItem]) -> some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 2) {
                    ForEach(items) { item in
                        Thumbnail(item: item, client: client, pixels: 120)
                            .frame(width: 24, height: 36)
                            .clipShape(.rect(cornerRadius: 3))
                            .padding(.horizontal, item.id == current ? 8 : 0)
                            .onTapGesture { show(item.id) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(proxy.size.width / 2 - 20, 0), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $stripID, anchor: .center)
            // Set after layout; an initial value doesn't get centred.
            .task {
                try? await Task.sleep(for: .milliseconds(50))
                stripID = current
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { scrubbing = true }
                if phase == .idle { scrubbing = false }
            }
            .onChange(of: stripID) { _, id in
                guard scrubbing, let id else { return }
                current = id
                pagerID = id
            }
        }
        .frame(height: 36)
    }

    private func show(_ id: String) {
        current = id
        pagerID = id
        withAnimation { stripID = id }
    }

    private var topBar: some View {
        HStack {
            circle("chevron.backward", "Back") { dismiss() }
            Spacer()
            if let item {
                VStack(spacing: 0) {
                    Text(place ?? item.date.formatted(.dateTime.day().month(.wide).year()))
                        .font(.headline)
                    Text(subtitle(item.date)).font(.caption)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 6)
                .glassEffect()
            }
            Spacer()
            Menu {
                if let item {
                    Button("Info", systemImage: "info.circle") { showInfo = true }
                    Label(item.isOnDevice ? "On this iPhone" : "Only on Immich",
                          systemImage: item.isOnDevice ? "iphone" : "cloud")
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 30, height: 30)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
        .padding(.horizontal)
    }

    private func subtitle(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let recent = Date.now.timeIntervalSince(date) < 6 * 86_400
        let day = recent ? date.formatted(.dateTime.weekday(.wide))
            : date.formatted(.dateTime.day().month(.abbreviated).year())
        return "\(day)  \(time)"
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
                Button("Info", systemImage: "info.circle") { showInfo = true }
                // Editing isn't built yet.
                Button("Edit", systemImage: "slider.horizontal.3") {}
                    .disabled(true)
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .tint(.primary)
            .padding(.horizontal, 24)
            .frame(height: 50)
            .glassEffect()
            Spacer()
            circle("trash", "Delete") {
                // iOS shows its own confirmation for iPhone photos.
                if item?.isOnDevice == true { delete() } else { confirmTrash = true }
            }
            .confirmationDialog("This photo is only on Immich.", isPresented: $confirmTrash, titleVisibility: .visible) {
                Button("Move to Immich Trash", role: .destructive) { delete() }
            }
        }
        .padding(.horizontal)
    }

    private func circle(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title2).frame(width: 34, height: 34)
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
            if let neighbor { show(neighbor) } else { dismiss() }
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
